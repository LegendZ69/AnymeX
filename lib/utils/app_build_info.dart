import 'dart:io';

import 'package:path/path.dart' as p;

/// Compile-time commit hash passed via `--dart-define=GIT_COMMIT=<sha>`.
const String kGitCommitDefine = String.fromEnvironment('GIT_COMMIT');

/// Compile-time branch passed via `--dart-define=GIT_BRANCH=<branch>`.
const String kGitBranchDefine = String.fromEnvironment('GIT_BRANCH');

/// Compile-time repository slug passed via `--dart-define=BUILD_REPO=<owner/repo>`.
const String kBuildRepoDefine = String.fromEnvironment('BUILD_REPO');

/// Compile-time upstream base commit (`git merge-base HEAD upstream/main`).
const String kUpstreamBaseCommitDefine =
    String.fromEnvironment('UPSTREAM_BASE_COMMIT');

/// Compile-time workspace directory used for local rebuilds.
const String kWorkspaceDirDefine =
    String.fromEnvironment('ANYMEX_WORKSPACE_DIR');

final RegExp _shaPattern = RegExp(r'^[0-9a-fA-F]{7,40}$');

/// Resolves build commit, branch, repository, and version comparison metadata.
class AppBuildInfo {
  const AppBuildInfo._();

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  static String shortSha(String sha) =>
      sha.length > 7 ? sha.substring(0, 7) : sha;

  static String? resolveLocalGitCommit({
    String? startPath,
    bool? checkGitCheckout,
  }) {
    final defined = kGitCommitDefine.trim();
    if (_shaPattern.hasMatch(defined)) return defined;

    final allowGit = checkGitCheckout ?? !_isFlutterTest;
    if (!allowGit) return null;

    final head = _readGitHead(startPath: startPath);
    if (head == null) return null;
    if (_shaPattern.hasMatch(head.content)) return head.content;
    if (!head.content.startsWith('ref: ')) return null;

    final refName = head.content.substring(5).trim();
    final refFile = File(p.join(head.gitDir.path, refName));
    if (refFile.existsSync()) {
      final sha = refFile.readAsStringSync().trim();
      if (_shaPattern.hasMatch(sha)) return sha;
    }

    final packedRefs = File(p.join(head.gitDir.path, 'packed-refs'));
    if (packedRefs.existsSync()) {
      for (final line in packedRefs.readAsLinesSync()) {
        final trimmed = line.trim();
        if (trimmed.isEmpty ||
            trimmed.startsWith('#') ||
            trimmed.startsWith('^')) {
          continue;
        }
        final parts = trimmed.split(' ');
        if (parts.length >= 2 && parts[1] == refName) {
          if (_shaPattern.hasMatch(parts[0])) return parts[0];
        }
      }
    }
    return null;
  }

  static String? resolveLocalGitBranch({
    String? startPath,
    bool? checkGitCheckout,
  }) {
    final defined = kGitBranchDefine.trim();
    if (defined.isNotEmpty) return defined;

    final allowGit = checkGitCheckout ?? !_isFlutterTest;
    if (!allowGit) return null;

    final head = _readGitHead(startPath: startPath);
    if (head == null) return null;
    const prefix = 'ref: refs/heads/';
    if (head.content.startsWith(prefix)) {
      final branch = head.content.substring(prefix.length).trim();
      if (branch.isNotEmpty) return branch;
    }
    return null;
  }

  static String? resolveBuildRepo() {
    final defined = kBuildRepoDefine.trim();
    return defined.isEmpty ? null : defined;
  }

  static String? resolveUpstreamBaseCommit() {
    final defined = kUpstreamBaseCommitDefine.trim();
    return _shaPattern.hasMatch(defined) ? defined : null;
  }

  static String? resolveWorkspaceDir() {
    final defined = kWorkspaceDirDefine.trim();
    if (defined.isNotEmpty && Directory(defined).existsSync()) {
      return defined;
    }
    final home = (Platform.environment['HOME'] ?? '').trim();
    if (home.isNotEmpty) {
      final candidate = p.join(home, 'Documents', 'AnymeX', 'better-anymex');
      if (Directory(p.join(candidate, '.git')).existsSync() ||
          File(p.join(candidate, '.git')).existsSync()) {
        return candidate;
      }
    }
    final head = _readGitHead();
    if (head != null) {
      final parent = head.gitDir.parent;
      if (File(p.join(parent.path, 'pubspec.yaml')).existsSync()) {
        return parent.path;
      }
    }
    return null;
  }

  static String? effectiveInstalledCommit({
    required String appVersion,
    String? settingsCommitSha,
    String? settingsCommitVersion,
    String? startPath,
    bool? checkGitCheckout,
  }) {
    final defined = kGitCommitDefine.trim();
    if (_shaPattern.hasMatch(defined)) return defined;

    final stored = settingsCommitSha?.trim() ?? '';
    if (stored.isNotEmpty &&
        settingsCommitVersion == appVersion &&
        _shaPattern.hasMatch(stored)) {
      return stored;
    }

    return resolveLocalGitCommit(
      startPath: startPath,
      checkGitCheckout: checkGitCheckout,
    );
  }

  static String? normalizeSha(String? raw) {
    final trimmed = raw?.trim() ?? '';
    return _shaPattern.hasMatch(trimmed) ? trimmed : null;
  }

  /// Compares two semver-like strings (`>0` when [a] > [b], `<0` when [a] < [b]).
  static int compareVersions(String a, String b) {
    String clean(String v) => v.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final ca = clean(a);
    final cb = clean(b);

    final aParts = ca.split('-');
    final bParts = cb.split('-');
    final aNums = aParts[0]
        .split('+')[0]
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();
    final bNums = bParts[0]
        .split('+')[0]
        .split('.')
        .map((e) => int.tryParse(e) ?? 0)
        .toList();

    final maxLen = aNums.length > bNums.length ? aNums.length : bNums.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < aNums.length ? aNums[i] : 0;
      final bv = i < bNums.length ? bNums[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }

    int buildOf(String v) {
      final idx = v.indexOf('+');
      if (idx == -1) return 0;
      return int.tryParse(v.substring(idx + 1).split('-')[0]) ?? 0;
    }

    final ab = buildOf(ca);
    final bb = buildOf(cb);
    if (ab != bb) return ab.compareTo(bb);

    final aHasPre = aParts.length > 1;
    final bHasPre = bParts.length > 1;
    if (aHasPre != bHasPre) {
      return aHasPre ? -1 : 1;
    }
    if (aHasPre && bHasPre) {
      return aParts[1].toLowerCase().compareTo(bParts[1].toLowerCase());
    }
    return 0;
  }

  static _GitHead? _readGitHead({String? startPath}) {
    final candidates = <String>[
      if (startPath != null) startPath,
      if (startPath == null) ...[
        File(Platform.resolvedExecutable).parent.path,
        Directory.current.path,
      ],
    ];
    for (final candidate in candidates) {
      final gitDir = _findGitDir(candidate);
      if (gitDir == null) continue;
      final headFile = File(p.join(gitDir.path, 'HEAD'));
      if (!headFile.existsSync()) continue;
      try {
        return _GitHead(gitDir, headFile.readAsStringSync().trim());
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  static Directory? _findGitDir(String startDir) {
    try {
      var current = Directory(startDir).absolute;
      for (var i = 0; i < 16; i++) {
        final dotGitDir = Directory(p.join(current.path, '.git'));
        if (dotGitDir.existsSync()) return dotGitDir;
        final dotGitFile = File(p.join(current.path, '.git'));
        if (dotGitFile.existsSync()) {
          final text = dotGitFile.readAsStringSync().trim();
          const marker = 'gitdir:';
          if (text.startsWith(marker)) {
            final target = text.substring(marker.length).trim();
            final resolved = p.isAbsolute(target)
                ? target
                : p.normalize(p.join(current.path, target));
            final dir = Directory(resolved);
            if (dir.existsSync()) return dir;
          }
        }
        final parent = current.parent;
        if (parent.path == current.path) break;
        current = parent;
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

class _GitHead {
  const _GitHead(this.gitDir, this.content);

  final Directory gitDir;
  final String content;
}
