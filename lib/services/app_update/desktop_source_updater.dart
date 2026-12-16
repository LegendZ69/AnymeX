import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anymex/services/app_update/desktop_app_updater.dart';
import 'package:anymex/services/app_update/github_update_service.dart';
import 'package:anymex/utils/app_build_info.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

enum SourceUpdateStage {
  downloadingSource,
  extractingSource,
  fetchingDependencies,
  buildingApp,
  installing,
}

class SourceUpdateProgress {
  const SourceUpdateProgress({
    required this.stage,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.detail,
  });

  final SourceUpdateStage stage;
  final int receivedBytes;
  final int totalBytes;
  final String? detail;
}

class SourceUpdateCancelledException implements Exception {
  const SourceUpdateCancelledException();
  @override
  String toString() => 'Source update cancelled';
}

/// Builds AnymeX from a GitHub commit (or the local checkout) on desktop and
/// atomically swaps + restarts the running application via [DesktopAppUpdater].
class DesktopSourceUpdater {
  DesktopSourceUpdater({
    DesktopAppUpdater? desktopUpdater,
    Map<String, String>? environment,
  })  : _desktopUpdater = desktopUpdater ?? DesktopAppUpdater(),
        _environment = environment ?? Platform.environment;

  final DesktopAppUpdater _desktopUpdater;
  final Map<String, String> _environment;

  Process? _activeProcess;
  bool _cancelled = false;

  static bool get isSupportedPlatform =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  static String? findFlutterExecutable({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final win = Platform.isWindows;
    final binName = win ? 'flutter.bat' : 'flutter';
    final candidates = <String>[];

    final flutterRoot = (env['FLUTTER_ROOT'] ?? '').trim();
    if (flutterRoot.isNotEmpty) {
      candidates.add(p.join(flutterRoot, 'bin', binName));
    }

    final rawPath = env['PATH'] ?? '';
    final sep = win ? ';' : ':';
    for (final dir in rawPath.split(sep)) {
      final clean = dir.trim();
      if (clean.isNotEmpty) candidates.add(p.join(clean, binName));
    }

    final home = (env['HOME'] ?? env['USERPROFILE'] ?? '').trim();
    if (home.isNotEmpty) {
      candidates.addAll([
        p.join(home, '.local', 'bin', binName),
        p.join(home, 'development', 'flutter', 'bin', binName),
        p.join(home, 'flutter', 'bin', binName),
        p.join(home, 'fvm', 'default', 'bin', binName),
        p.join(home, '.fvm', 'default', 'bin', binName),
      ]);
    }
    if (!win) {
      candidates.addAll([
        '/opt/homebrew/bin/flutter',
        '/usr/local/bin/flutter',
        '/opt/flutter/bin/flutter',
      ]);
    }

    final seen = <String>{};
    for (final c in candidates) {
      if (seen.add(c) && File(c).existsSync()) return c;
    }
    return null;
  }

  static bool canBuildLocally() =>
      isSupportedPlatform && findFlutterExecutable() != null;

  static Map<String, String> buildEnvironment({
    required String flutterExecutable,
    Map<String, String>? baseEnvironment,
    String? cargoTargetDir,
  }) {
    final win = Platform.isWindows;
    final env = Map<String, String>.from(
      baseEnvironment ?? Platform.environment,
    );
    final sep = win ? ';' : ':';
    final home = (env['HOME'] ?? env['USERPROFILE'] ?? '').trim();
    final extraPaths = <String>[
      p.dirname(flutterExecutable),
      if (home.isNotEmpty) p.join(home, '.local', 'bin'),
      if (home.isNotEmpty) p.join(home, '.cargo', 'bin'),
      if (!win) ...[
        '/opt/homebrew/bin',
        '/opt/homebrew/sbin',
        '/usr/local/bin',
        '/usr/bin',
        '/bin',
        '/usr/sbin',
        '/sbin',
      ],
    ];
    final existing = (env['PATH'] ?? '')
        .split(sep)
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    final merged = <String>[];
    final seen = <String>{};
    for (final entry in [...extraPaths, ...existing]) {
      if (entry.isNotEmpty && seen.add(entry)) merged.add(entry);
    }
    env['PATH'] = merged.join(sep);
    if (!win) {
      env.putIfAbsent('LANG', () => 'en_US.UTF-8');
      env.putIfAbsent('LC_ALL', () => 'en_US.UTF-8');
    }
    if (cargoTargetDir != null && cargoTargetDir.trim().isNotEmpty) {
      env.putIfAbsent('CARGO_TARGET_DIR', () => cargoTargetDir.trim());
    }
    return env;
  }

  static Directory? resolvePersistentCacheDir({
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    if (Platform.isWindows) {
      final localAppData =
          (env['LOCALAPPDATA'] ?? env['APPDATA'] ?? '').trim();
      if (localAppData.isEmpty) return null;
      return Directory(p.join(localAppData, 'anymex', 'source_builds'));
    }
    final xdgCache = (env['XDG_CACHE_HOME'] ?? '').trim();
    if (xdgCache.isNotEmpty) {
      return Directory(p.join(xdgCache, 'anymex', 'source_builds'));
    }
    final home = (env['HOME'] ?? '').trim();
    if (home.isEmpty) return null;
    return Directory(p.join(home, '.cache', 'anymex', 'source_builds'));
  }

  Future<void> cancel() async {
    _cancelled = true;
    final proc = _activeProcess;
    _activeProcess = null;
    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
    }
  }

  void _checkCancelled() {
    if (_cancelled) throw const SourceUpdateCancelledException();
  }

  Future<int> _runStreaming(
    String executable,
    List<String> args, {
    required String workingDirectory,
    required Map<String, String> env,
    required void Function(String line) onLine,
  }) async {
    _checkCancelled();
    final proc = await Process.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: env,
    );
    _activeProcess = proc;
    final tail = <String>[];
    void handleChunk(String line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) return;
      tail.add(trimmed);
      if (tail.length > 25) tail.removeAt(0);
      onLine(trimmed);
    }

    final subOut = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleChunk);
    final subErr = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleChunk);

    final exitCode = await proc.exitCode;
    await subOut.cancel();
    await subErr.cancel();
    if (identical(_activeProcess, proc)) _activeProcess = null;
    _checkCancelled();
    if (exitCode != 0) {
      throw ProcessException(
        executable,
        args,
        tail.take(10).join('\n'),
        exitCode,
      );
    }
    return exitCode;
  }

  /// Rebuilds directly from the local `better-anymex` git workspace (macOS).
  Future<DesktopInstallOutcome> rebuildLocalWorkspace({
    required Directory workspaceDir,
    required Directory workDir,
    required void Function(SourceUpdateProgress progress) onProgress,
    Future<void> Function(String? builtVersion, String? builtCommit)?
        onBeforeExit,
  }) async {
    _cancelled = false;
    final flutter = findFlutterExecutable(environment: _environment);
    if (flutter == null) {
      throw StateError('Flutter SDK was not found on this machine.');
    }

    final env = buildEnvironment(
      flutterExecutable: flutter,
      baseEnvironment: _environment,
    );

    final sha = AppBuildInfo.resolveLocalGitCommit(
          startPath: workspaceDir.path,
          checkGitCheckout: true,
        ) ??
        '';
    final branch = AppBuildInfo.resolveLocalGitBranch(
          startPath: workspaceDir.path,
          checkGitCheckout: true,
        ) ??
        'better-anymex';

    return _buildAndInstallFromSourceDir(
      sourceDir: workspaceDir,
      workDir: workDir,
      flutter: flutter,
      env: env,
      commitSha: sha,
      branch: branch,
      repoSlug: AppBuildInfo.resolveBuildRepo() ?? UpdateRepoPreset.fork.slug,
      onProgress: onProgress,
      onBeforeExit: (ver) async => await onBeforeExit?.call(ver, sha),
    );
  }

  /// Fetches [commitSha] from [repo], compiles it, and swaps + restarts the app.
  Future<DesktopInstallOutcome> updateToCommit({
    required GitHubRepoSpec repo,
    required String commitSha,
    required Directory workDir,
    required void Function(SourceUpdateProgress progress) onProgress,
    Future<void> Function(String? builtVersion)? onBeforeExit,
  }) async {
    _cancelled = false;
    final flutter = findFlutterExecutable(environment: _environment);
    if (flutter == null) {
      throw StateError('Flutter SDK was not found on this machine.');
    }

    final cacheRoot = resolvePersistentCacheDir(environment: _environment) ??
        Directory(p.join(workDir.path, 'cache'));
    await cacheRoot.create(recursive: true);

    final cargoTargetDir = p.join(cacheRoot.path, 'cargo_target');
    final env = buildEnvironment(
      flutterExecutable: flutter,
      baseEnvironment: _environment,
      cargoTargetDir: cargoTargetDir,
    );

    final repoKey =
        '${repo.owner}_${repo.repo}'.toLowerCase().replaceAll(RegExp(r'[^a-z0-9._-]'), '_');
    final sourceDir = Directory(p.join(cacheRoot.path, 'repos', repoKey));

    onProgress(
      SourceUpdateProgress(
        stage: SourceUpdateStage.downloadingSource,
        detail: 'Fetching ${AppBuildInfo.shortSha(commitSha)} from ${repo.slug}...',
      ),
    );

    var preparedWithGit = false;
    try {
      final gitCheck = await Process.run('git', ['--version'], environment: env);
      if (gitCheck.exitCode == 0) {
        if (!Directory(p.join(sourceDir.path, '.git')).existsSync()) {
          await sourceDir.create(recursive: true);
          await _runStreaming(
            'git',
            ['init'],
            workingDirectory: sourceDir.path,
            env: env,
            onLine: (_) {},
          );
          await _runStreaming(
            'git',
            ['remote', 'add', 'origin', '${repo.htmlUrl}.git'],
            workingDirectory: sourceDir.path,
            env: env,
            onLine: (_) {},
          );
        } else {
          await Process.run(
            'git',
            ['remote', 'set-url', 'origin', '${repo.htmlUrl}.git'],
            workingDirectory: sourceDir.path,
            environment: env,
          );
        }

        await _runStreaming(
          'git',
          ['fetch', '--depth=1', 'origin', commitSha],
          workingDirectory: sourceDir.path,
          env: env,
          onLine: (line) => onProgress(
            SourceUpdateProgress(
              stage: SourceUpdateStage.downloadingSource,
              detail: line,
            ),
          ),
        );
        await _runStreaming(
          'git',
          ['checkout', '--force', '--detach', 'FETCH_HEAD'],
          workingDirectory: sourceDir.path,
          env: env,
          onLine: (_) {},
        );
        preparedWithGit = true;
      }
    } catch (_) {
      preparedWithGit = false;
    }

    if (!preparedWithGit) {
      // Fallback: download source tarball from codeload.github.com
      final archiveUri = repo.sourceArchiveUri(commitSha, zip: Platform.isWindows);
      final archiveFile = File(
        p.join(workDir.path, Platform.isWindows ? 'src.zip' : 'src.tar.gz'),
      );
      final client = http.Client();
      try {
        final req = http.Request('GET', archiveUri);
        final res = await client.send(req);
        if (res.statusCode != 200) {
          throw HttpException('HTTP ${res.statusCode}', uri: archiveUri);
        }
        final total = res.contentLength ?? 0;
        var received = 0;
        final sink = archiveFile.openWrite();
        await for (final chunk in res.stream) {
          _checkCancelled();
          sink.add(chunk);
          received += chunk.length;
          onProgress(
            SourceUpdateProgress(
              stage: SourceUpdateStage.downloadingSource,
              receivedBytes: received,
              totalBytes: total,
            ),
          );
        }
        await sink.flush();
        await sink.close();
      } finally {
        client.close();
      }

      onProgress(
        const SourceUpdateProgress(
          stage: SourceUpdateStage.extractingSource,
          detail: 'Extracting source archive...',
        ),
      );
      if (sourceDir.existsSync()) {
        await sourceDir.delete(recursive: true);
      }
      await sourceDir.create(recursive: true);
      if (Platform.isWindows) {
        await DesktopAppUpdater.extractZipSecure(archiveFile, sourceDir);
      } else {
        await _runStreaming(
          'tar',
          ['-xzf', archiveFile.path, '--strip-components=1', '-C', sourceDir.path],
          workingDirectory: workDir.path,
          env: env,
          onLine: (_) {},
        );
      }
    }

    // Ensure `.env` exists (copy from running bundle or local workspace if absent)
    final envFile = File(p.join(sourceDir.path, '.env'));
    if (!envFile.existsSync()) {
      final localWs = AppBuildInfo.resolveWorkspaceDir();
      final candidatePaths = [
        if (localWs != null) p.join(localWs, '.env'),
        if (Platform.isMacOS)
          '/Applications/Better AnymeX.app/Contents/Frameworks/App.framework/Resources/flutter_assets/.env',
        if (Platform.isMacOS)
          '/Applications/AnymeX.app/Contents/Frameworks/App.framework/Resources/flutter_assets/.env',
      ];
      var copied = false;
      for (final c in candidatePaths) {
        if (File(c).existsSync()) {
          await File(c).copy(envFile.path);
          copied = true;
          break;
        }
      }
      if (!copied) {
        await envFile.writeAsString('');
      }
    }

    return _buildAndInstallFromSourceDir(
      sourceDir: sourceDir,
      workDir: workDir,
      flutter: flutter,
      env: env,
      commitSha: commitSha,
      branch: repo.branch,
      repoSlug: repo.slug,
      onProgress: onProgress,
      onBeforeExit: onBeforeExit,
    );
  }

  Future<DesktopInstallOutcome> _buildAndInstallFromSourceDir({
    required Directory sourceDir,
    required Directory workDir,
    required String flutter,
    required Map<String, String> env,
    required String commitSha,
    required String branch,
    required String repoSlug,
    required void Function(SourceUpdateProgress progress) onProgress,
    Future<void> Function(String? builtVersion)? onBeforeExit,
  }) async {
    onProgress(
      const SourceUpdateProgress(
        stage: SourceUpdateStage.fetchingDependencies,
        detail: 'Running flutter pub get...',
      ),
    );
    await _runStreaming(
      flutter,
      ['pub', 'get'],
      workingDirectory: sourceDir.path,
      env: env,
      onLine: (line) => onProgress(
        SourceUpdateProgress(
          stage: SourceUpdateStage.fetchingDependencies,
          detail: line,
        ),
      ),
    );

    final platformTarget = Platform.isMacOS
        ? 'macos'
        : Platform.isWindows
            ? 'windows'
            : 'linux';
    final buildArgs = <String>[
      'build',
      platformTarget,
      '--release',
      if (commitSha.isNotEmpty) '--dart-define=GIT_COMMIT=$commitSha',
      if (branch.isNotEmpty) '--dart-define=GIT_BRANCH=$branch',
      if (repoSlug.isNotEmpty) '--dart-define=BUILD_REPO=$repoSlug',
      '--dart-define=ANYMEX_WORKSPACE_DIR=${sourceDir.path}',
    ];

    onProgress(
      SourceUpdateProgress(
        stage: SourceUpdateStage.buildingApp,
        detail: 'Building $platformTarget release...',
      ),
    );
    await _runStreaming(
      flutter,
      buildArgs,
      workingDirectory: sourceDir.path,
      env: env,
      onLine: (line) => onProgress(
        SourceUpdateProgress(
          stage: SourceUpdateStage.buildingApp,
          detail: line,
        ),
      ),
    );

    final builtVersion = _extractPubspecVersion(sourceDir);
    final builtBundle = _findBuiltBundle(sourceDir);
    if (builtBundle == null) {
      throw const FileSystemException(
        'Build succeeded, but the release application bundle could not be found.',
      );
    }

    onProgress(
      const SourceUpdateProgress(
        stage: SourceUpdateStage.installing,
        detail: 'Installing updated app and restarting...',
      ),
    );
    return _desktopUpdater.installFromBuiltBundle(
      builtBundleDir: builtBundle,
      workDir: workDir,
      onBeforeExit: () async => onBeforeExit?.call(builtVersion),
    );
  }

  static String? _extractPubspecVersion(Directory sourceDir) {
    try {
      final pubspec = File(p.join(sourceDir.path, 'pubspec.yaml'));
      if (!pubspec.existsSync()) return null;
      for (final line in pubspec.readAsLinesSync()) {
        final match = RegExp(r'^version:\s*([^\s+]+)').firstMatch(line.trim());
        if (match != null) return match.group(1);
      }
    } catch (_) {}
    return null;
  }

  static Directory? _findBuiltBundle(Directory sourceDir) {
    if (Platform.isMacOS) {
      final dir = Directory(
        p.join(sourceDir.path, 'build', 'macos', 'Build', 'Products', 'Release'),
      );
      if (!dir.existsSync()) return null;
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is Directory && entity.path.endsWith('.app')) return entity;
      }
      return null;
    }
    if (Platform.isWindows) {
      final dir = Directory(
        p.join(sourceDir.path, 'build', 'windows', 'x64', 'runner', 'Release'),
      );
      return dir.existsSync() ? dir : null;
    }
    if (Platform.isLinux) {
      for (final arch in ['x64', 'arm64']) {
        final dir = Directory(
          p.join(sourceDir.path, 'build', 'linux', arch, 'release', 'bundle'),
        );
        if (dir.existsSync()) return dir;
      }
    }
    return null;
  }
}
