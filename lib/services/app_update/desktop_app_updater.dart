import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:anymex/services/app_update/github_update_service.dart';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

extension _IterableFirstWhereOrNull<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T element) test) {
    for (final element in this) {
      if (test(element)) return element;
    }
    return null;
  }
}

enum LinuxInstallKind { appImage, deb, rpm, portableZip }

enum DesktopAssetKind {
  macOsTarGz,
  macOsDmg,
  macOsZip,
  macOsPkg,
  windowsExe,
  windowsMsix,
  windowsZip,
  linuxAppImage,
  linuxDeb,
  linuxRpm,
  linuxZip,
}

class DesktopAssetSelection {
  const DesktopAssetSelection({
    required this.asset,
    required this.kind,
    required this.replacesAndRestarts,
  });

  final UpdateAsset asset;
  final DesktopAssetKind kind;
  final bool replacesAndRestarts;
}

enum DesktopInstallOutcome {
  restartingForUpdate,
  openedExternalInstaller,
  installedExternally,
}

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
});

typedef DetachedProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  ProcessStartMode mode,
});

UpdateAsset? pickApk(List<UpdateAsset> assets, List<String> abis) {
  final apks = assets
      .where((asset) => asset.fileName.toLowerCase().endsWith('.apk'))
      .toList();
  for (final abi in abis) {
    for (final apk in apks) {
      if (apk.fileName.toLowerCase().contains(abi.toLowerCase())) return apk;
    }
  }
  return apks.firstWhereOrNull(
        (a) => a.fileName.toLowerCase().contains('universal'),
      ) ??
      apks.firstOrNull;
}

DesktopAssetSelection? pickMacOsAsset(List<UpdateAsset> assets) {
  final appTarGz = assets.firstWhereOrNull((a) {
    final lower = a.fileName.toLowerCase();
    return lower.endsWith('.app.tar.gz') ||
        (lower.endsWith('.tar.gz') &&
            (lower.contains('macos') || lower.contains('darwin')));
  });
  if (appTarGz != null) {
    return DesktopAssetSelection(
      asset: appTarGz,
      kind: DesktopAssetKind.macOsTarGz,
      replacesAndRestarts: true,
    );
  }
  final dmg = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.dmg'),
  );
  if (dmg != null) {
    return DesktopAssetSelection(
      asset: dmg,
      kind: DesktopAssetKind.macOsDmg,
      replacesAndRestarts: true,
    );
  }
  final zip = assets.firstWhereOrNull((a) {
    final lower = a.fileName.toLowerCase();
    return lower.endsWith('.zip') &&
        (lower.contains('macos') || lower.contains('darwin'));
  });
  if (zip != null) {
    return DesktopAssetSelection(
      asset: zip,
      kind: DesktopAssetKind.macOsZip,
      replacesAndRestarts: true,
    );
  }
  final pkg = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.pkg'),
  );
  if (pkg != null) {
    return DesktopAssetSelection(
      asset: pkg,
      kind: DesktopAssetKind.macOsPkg,
      replacesAndRestarts: false,
    );
  }
  return null;
}

DesktopAssetSelection? pickWindowsAsset(
  List<UpdateAsset> assets, {
  bool preferZip = false,
}) {
  final zip = assets.firstWhereOrNull((a) {
    final lower = a.fileName.toLowerCase();
    return lower.endsWith('.zip') &&
        (lower.contains('windows') || lower.contains('win'));
  });
  final exe = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.exe'),
  );
  final msix = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.msix'),
  );

  if (preferZip && zip != null) {
    return DesktopAssetSelection(
      asset: zip,
      kind: DesktopAssetKind.windowsZip,
      replacesAndRestarts: true,
    );
  }
  if (exe != null) {
    return DesktopAssetSelection(
      asset: exe,
      kind: DesktopAssetKind.windowsExe,
      replacesAndRestarts: true,
    );
  }
  if (msix != null) {
    return DesktopAssetSelection(
      asset: msix,
      kind: DesktopAssetKind.windowsMsix,
      replacesAndRestarts: false,
    );
  }
  if (zip != null) {
    return DesktopAssetSelection(
      asset: zip,
      kind: DesktopAssetKind.windowsZip,
      replacesAndRestarts: true,
    );
  }
  return null;
}

DesktopAssetSelection? pickLinuxAsset(
  List<UpdateAsset> assets, {
  LinuxInstallKind kind = LinuxInstallKind.appImage,
}) {
  final appImage = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.appimage'),
  );
  final deb = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.deb'),
  );
  final rpm = assets.firstWhereOrNull(
    (a) => a.fileName.toLowerCase().endsWith('.rpm'),
  );
  final zip = assets.firstWhereOrNull((a) {
    final lower = a.fileName.toLowerCase();
    return lower.endsWith('.zip') && lower.contains('linux');
  });

  DesktopAssetSelection? wrap(UpdateAsset? asset, DesktopAssetKind assetKind) {
    if (asset == null) return null;
    return DesktopAssetSelection(
      asset: asset,
      kind: assetKind,
      replacesAndRestarts: assetKind == DesktopAssetKind.linuxAppImage ||
          assetKind == DesktopAssetKind.linuxZip,
    );
  }

  final ordered = switch (kind) {
    LinuxInstallKind.appImage => [
        wrap(appImage, DesktopAssetKind.linuxAppImage),
        wrap(deb, DesktopAssetKind.linuxDeb),
        wrap(rpm, DesktopAssetKind.linuxRpm),
        wrap(zip, DesktopAssetKind.linuxZip),
      ],
    LinuxInstallKind.deb => [
        wrap(deb, DesktopAssetKind.linuxDeb),
        wrap(appImage, DesktopAssetKind.linuxAppImage),
        wrap(zip, DesktopAssetKind.linuxZip),
        wrap(rpm, DesktopAssetKind.linuxRpm),
      ],
    LinuxInstallKind.rpm => [
        wrap(rpm, DesktopAssetKind.linuxRpm),
        wrap(appImage, DesktopAssetKind.linuxAppImage),
        wrap(zip, DesktopAssetKind.linuxZip),
        wrap(deb, DesktopAssetKind.linuxDeb),
      ],
    LinuxInstallKind.portableZip => [
        wrap(zip, DesktopAssetKind.linuxZip),
        wrap(appImage, DesktopAssetKind.linuxAppImage),
        wrap(deb, DesktopAssetKind.linuxDeb),
        wrap(rpm, DesktopAssetKind.linuxRpm),
      ],
  };

  return ordered.whereType<DesktopAssetSelection>().firstOrNull;
}

LinuxInstallKind detectLinuxInstallKind({
  String? executablePath,
  Map<String, String>? environment,
  bool Function(String path)? fileExists,
}) {
  final env = environment ?? Platform.environment;
  if ((env['APPIMAGE'] ?? '').trim().isNotEmpty) {
    return LinuxInstallKind.appImage;
  }
  final exists = fileExists ?? ((path) => File(path).existsSync());
  final exe = executablePath ?? Platform.resolvedExecutable;
  if (exe.startsWith('/usr/bin/') || exe.startsWith('/usr/local/bin/')) {
    if (exists('/etc/debian_version')) return LinuxInstallKind.deb;
    if (exists('/etc/redhat-release') || exists('/etc/fedora-release')) {
      return LinuxInstallKind.rpm;
    }
  }
  final exeDir = File(exe).parent.path;
  if (exists(p.join(exeDir, 'lib', 'libapp.so')) ||
      exists(p.join(exeDir, 'data', 'flutter_assets'))) {
    return LinuxInstallKind.portableZip;
  }
  return LinuxInstallKind.appImage;
}

bool isWindowsPortableInstall({
  String? executablePath,
  bool Function(String path)? fileExists,
}) {
  final exists = fileExists ?? ((path) => File(path).existsSync());
  final exeDir = File(executablePath ?? Platform.resolvedExecutable).parent.path;
  if (exists(p.join(exeDir, 'unins000.exe'))) return false;
  return !exeDir.toLowerCase().contains(r'\program files');
}

Directory? macOsBundleForExecutable(String executablePath) {
  final macOsDir = File(executablePath).parent;
  if (p.basename(macOsDir.path) != 'MacOS') return null;
  final contentsDir = macOsDir.parent;
  if (p.basename(contentsDir.path) != 'Contents') return null;
  final bundleDir = contentsDir.parent;
  if (!bundleDir.path.endsWith('.app')) return null;
  return bundleDir;
}

DesktopAssetSelection? pickDesktopAsset(
  List<UpdateAsset> assets, {
  bool? isMacOS,
  bool? isWindows,
  bool? isLinux,
  bool? preferWindowsZip,
  LinuxInstallKind? linuxInstallKind,
}) {
  if (isMacOS ?? Platform.isMacOS) return pickMacOsAsset(assets);
  if (isWindows ?? Platform.isWindows) {
    return pickWindowsAsset(
      assets,
      preferZip: preferWindowsZip ?? isWindowsPortableInstall(),
    );
  }
  if (isLinux ?? Platform.isLinux) {
    return pickLinuxAsset(
      assets,
      kind: linuxInstallKind ?? detectLinuxInstallKind(),
    );
  }
  return null;
}

bool hasPlatformAssets(List<UpdateAsset> assets) {
  if (assets.isEmpty) return false;
  if (Platform.isAndroid) {
    return assets.any((a) => a.fileName.toLowerCase().endsWith('.apk'));
  }
  if (Platform.isIOS) {
    return assets.any((a) => a.fileName.toLowerCase().endsWith('.ipa'));
  }
  if (Platform.isMacOS) return pickMacOsAsset(assets) != null;
  if (Platform.isWindows) return pickWindowsAsset(assets) != null;
  if (Platform.isLinux) return pickLinuxAsset(assets) != null;
  return true;
}

class DesktopAppUpdater {
  DesktopAppUpdater({
    ProcessRunner? runProcess,
    DetachedProcessStarter? startDetached,
    VoidCallback? exitApp,
    String? executablePath,
    Map<String, String>? environment,
    int? currentPid,
  })  : _runProcess = runProcess ?? _defaultRunProcess,
        _startDetached = startDetached ?? _defaultStartDetached,
        _exitApp = exitApp ?? (() => exit(0)),
        _executablePath = executablePath ?? Platform.resolvedExecutable,
        _environment = environment ?? Platform.environment,
        _currentPid = currentPid ?? pid;

  final ProcessRunner _runProcess;
  final DetachedProcessStarter _startDetached;
  final VoidCallback _exitApp;
  final String _executablePath;
  final Map<String, String> _environment;
  final int _currentPid;

  static Future<ProcessResult> _defaultRunProcess(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) =>
      Process.run(executable, arguments, workingDirectory: workingDirectory);

  static Future<Process> _defaultStartDetached(
    String executable,
    List<String> arguments, {
    ProcessStartMode mode = ProcessStartMode.detached,
  }) =>
      Process.start(executable, arguments, mode: mode);

  Future<DesktopInstallOutcome> install({
    required File downloadedFile,
    required DesktopAssetSelection selection,
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) {
    return switch (selection.kind) {
      DesktopAssetKind.macOsTarGz => _installMacOsTarGz(
          downloadedFile,
          workDir: workDir,
          onBeforeExit: onBeforeExit,
        ),
      DesktopAssetKind.macOsDmg => _installMacOsDmg(
          downloadedFile,
          workDir: workDir,
          onBeforeExit: onBeforeExit,
        ),
      DesktopAssetKind.macOsZip => _installMacOsZip(
          downloadedFile,
          workDir: workDir,
          onBeforeExit: onBeforeExit,
        ),
      DesktopAssetKind.macOsPkg => _openWithMacOs(downloadedFile),
      DesktopAssetKind.windowsExe => _installWindowsExe(
          downloadedFile,
          onBeforeExit: onBeforeExit,
        ),
      DesktopAssetKind.windowsMsix => _installWindowsMsix(downloadedFile),
      DesktopAssetKind.windowsZip => _installWindowsZip(
          downloadedFile,
          workDir: workDir,
          onBeforeExit: onBeforeExit,
        ),
      DesktopAssetKind.linuxAppImage => _installLinuxAppImage(
          downloadedFile,
          workDir: workDir,
          onBeforeExit: onBeforeExit,
        ),
      DesktopAssetKind.linuxDeb => _installLinuxPackage(
          downloadedFile,
          tool: 'dpkg',
          args: ['-i', downloadedFile.path],
        ),
      DesktopAssetKind.linuxRpm => _installLinuxPackage(
          downloadedFile,
          tool: 'rpm',
          args: ['-Uvh', downloadedFile.path],
        ),
      DesktopAssetKind.linuxZip => _installLinuxZip(
          downloadedFile,
          workDir: workDir,
          onBeforeExit: onBeforeExit,
        ),
    };
  }

  Future<DesktopInstallOutcome> installFromBuiltBundle({
    required Directory builtBundleDir,
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    if (Platform.isMacOS) {
      final targetApp = macOsBundleForExecutable(_executablePath);
      if (targetApp == null || !_isDirectoryWritable(targetApp.parent)) {
        return _openWithMacOs(File(builtBundleDir.parent.path));
      }
      final stageDir = await Directory(
        p.join(workDir.path, 'stage'),
      ).create(recursive: true);
      final stagedApp = Directory(
        p.join(stageDir.path, p.basename(targetApp.path)),
      );
      if (stagedApp.existsSync()) {
        await stagedApp.delete(recursive: true);
      }
      var cloned = false;
      try {
        final cloneRes = await _runProcess('cp', [
          '-cR',
          builtBundleDir.path,
          stagedApp.path,
        ]);
        cloned = cloneRes.exitCode == 0 && _looksLikeValidMacApp(stagedApp);
      } catch (_) {
        cloned = false;
      }
      if (!cloned) {
        if (stagedApp.existsSync()) {
          await stagedApp.delete(recursive: true);
        }
        final copy = await _runProcess('ditto', [
          builtBundleDir.path,
          stagedApp.path,
        ]);
        if (copy.exitCode != 0) {
          throw ProcessException(
            'ditto',
            [builtBundleDir.path, stagedApp.path],
            '${copy.stderr}',
            copy.exitCode,
          );
        }
      }
      if (!_looksLikeValidMacApp(stagedApp)) {
        throw const FileSystemException(
          'Built macOS .app bundle is missing Contents/MacOS',
        );
      }
      return _launchMacOsSwapAndRestart(
        stagedApp: stagedApp,
        targetApp: targetApp,
        workDir: workDir,
        onBeforeExit: onBeforeExit,
      );
    }

    if (Platform.isWindows) {
      final exeFile = File(_executablePath);
      final appDir = exeFile.parent;
      if (!_isDirectoryWritable(appDir)) {
        await _startDetached('explorer.exe', [builtBundleDir.path]);
        return DesktopInstallOutcome.openedExternalInstaller;
      }
      final scriptFile = File(p.join(workDir.path, 'apply_update.ps1'));
      await scriptFile.writeAsString(
        buildWindowsZipSwapScript(
          pid: _currentPid,
          stagedDirPath: builtBundleDir.path,
          targetDirPath: appDir.path,
          executablePath: exeFile.path,
          cleanupPath: workDir.path,
        ),
      );
      await onBeforeExit?.call();
      await _startDetached('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        scriptFile.path,
      ]);
      _exitApp();
      return DesktopInstallOutcome.restartingForUpdate;
    }

    if (Platform.isLinux) {
      final exeFile = File(_executablePath);
      final appDir = exeFile.parent;
      if (!_isDirectoryWritable(appDir)) {
        await _startDetached('xdg-open', [builtBundleDir.path]);
        return DesktopInstallOutcome.openedExternalInstaller;
      }
      final scriptFile = File(p.join(workDir.path, 'apply_update.sh'));
      await scriptFile.writeAsString(
        buildLinuxBundleSwapScript(
          pid: _currentPid,
          stagedDirPath: builtBundleDir.path,
          targetDirPath: appDir.path,
          executablePath: exeFile.path,
          cleanupPath: workDir.path,
        ),
      );
      await _runProcess('chmod', ['+x', scriptFile.path]);
      await onBeforeExit?.call();
      await _startDetached('/bin/sh', [scriptFile.path]);
      _exitApp();
      return DesktopInstallOutcome.restartingForUpdate;
    }

    throw UnsupportedError('Desktop bundle installation is not supported here');
  }

  Future<DesktopInstallOutcome> _installMacOsTarGz(
    File tarGzFile, {
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    final targetApp = macOsBundleForExecutable(_executablePath);
    if (targetApp == null || !_isDirectoryWritable(targetApp.parent)) {
      return _openWithMacOs(tarGzFile);
    }

    final extractDir = await Directory(
      p.join(workDir.path, 'extract'),
    ).create(recursive: true);
    final untar = await _runProcess('tar', [
      '-xzf',
      tarGzFile.path,
      '-C',
      extractDir.path,
    ]);
    if (untar.exitCode != 0) {
      throw ProcessException(
        'tar',
        ['-xzf', tarGzFile.path, '-C', extractDir.path],
        '${untar.stderr}'.trim(),
        untar.exitCode,
      );
    }
    var extractedApp = _findAppBundle(extractDir);
    if (extractedApp == null && _looksLikeValidMacApp(extractDir)) {
      extractedApp = extractDir;
    }
    if (extractedApp == null || !_looksLikeValidMacApp(extractedApp)) {
      throw const FileSystemException(
        'No valid .app bundle found inside .tar.gz update archive',
      );
    }
    return _launchMacOsSwapAndRestart(
      stagedApp: extractedApp,
      targetApp: targetApp,
      workDir: workDir,
      onBeforeExit: onBeforeExit,
    );
  }

  Future<DesktopInstallOutcome> _installMacOsDmg(
    File dmgFile, {
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    final targetApp = macOsBundleForExecutable(_executablePath);
    if (targetApp == null || !_isDirectoryWritable(targetApp.parent)) {
      return _openWithMacOs(dmgFile);
    }

    final mountDir = await Directory(
      p.join(workDir.path, 'mount'),
    ).create(recursive: true);
    final stageDir = await Directory(
      p.join(workDir.path, 'stage'),
    ).create(recursive: true);

    final attach = await _runProcess('hdiutil', [
      'attach',
      dmgFile.path,
      '-nobrowse',
      '-readonly',
      '-mountpoint',
      mountDir.path,
    ]);
    if (attach.exitCode != 0) {
      throw ProcessException(
        'hdiutil',
        ['attach', dmgFile.path],
        '${attach.stderr}'.trim(),
        attach.exitCode,
      );
    }

    final stagedApp = Directory(
      p.join(stageDir.path, p.basename(targetApp.path)),
    );
    try {
      final mountedApp = _findAppBundle(mountDir);
      if (mountedApp == null) {
        throw const FileSystemException('No .app bundle found inside DMG');
      }
      final copy = await _runProcess('ditto', [
        mountedApp.path,
        stagedApp.path,
      ]);
      if (copy.exitCode != 0) {
        throw ProcessException(
          'ditto',
          [mountedApp.path, stagedApp.path],
          '${copy.stderr}',
          copy.exitCode,
        );
      }
      if (!_looksLikeValidMacApp(stagedApp)) {
        throw const FileSystemException(
          'Staged macOS .app bundle is missing Contents/MacOS',
        );
      }
    } finally {
      await _runProcess('hdiutil', ['detach', mountDir.path, '-force']);
    }
    return _launchMacOsSwapAndRestart(
      stagedApp: stagedApp,
      targetApp: targetApp,
      workDir: workDir,
      onBeforeExit: onBeforeExit,
    );
  }

  Future<DesktopInstallOutcome> _installMacOsZip(
    File zipFile, {
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    final targetApp = macOsBundleForExecutable(_executablePath);
    if (targetApp == null || !_isDirectoryWritable(targetApp.parent)) {
      return _openWithMacOs(zipFile);
    }

    final extractDir = await Directory(
      p.join(workDir.path, 'extract'),
    ).create(recursive: true);
    final unzip = await _runProcess('ditto', [
      '-xk',
      zipFile.path,
      extractDir.path,
    ]);
    if (unzip.exitCode != 0) {
      throw ProcessException(
        'ditto',
        ['-xk', zipFile.path, extractDir.path],
        '${unzip.stderr}',
        unzip.exitCode,
      );
    }
    final extractedApp = _findAppBundle(extractDir);
    if (extractedApp == null || !_looksLikeValidMacApp(extractedApp)) {
      throw const FileSystemException(
        'No valid .app bundle found inside update archive',
      );
    }
    return _launchMacOsSwapAndRestart(
      stagedApp: extractedApp,
      targetApp: targetApp,
      workDir: workDir,
      onBeforeExit: onBeforeExit,
    );
  }

  Future<DesktopInstallOutcome> _launchMacOsSwapAndRestart({
    required Directory stagedApp,
    required Directory targetApp,
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    final backupApp = Directory('${targetApp.path}.bak');
    final scriptFile = File(p.join(workDir.path, 'apply_update.sh'));
    await scriptFile.writeAsString(
      buildMacOsSwapScript(
        pid: _currentPid,
        stagedAppPath: stagedApp.path,
        targetAppPath: targetApp.path,
        backupAppPath: backupApp.path,
        cleanupPath: workDir.path,
      ),
    );
    await _runProcess('chmod', ['+x', scriptFile.path]);
    await onBeforeExit?.call();
    await _startDetached('/bin/sh', [scriptFile.path]);
    _exitApp();
    return DesktopInstallOutcome.restartingForUpdate;
  }

  Future<DesktopInstallOutcome> _openWithMacOs(File file) async {
    final res = await _runProcess('open', [file.path]);
    if (res.exitCode != 0) {
      throw ProcessException('open', [file.path], '${res.stderr}', res.exitCode);
    }
    return DesktopInstallOutcome.openedExternalInstaller;
  }

  Future<DesktopInstallOutcome> _installWindowsExe(
    File exeFile, {
    Future<void> Function()? onBeforeExit,
  }) async {
    await onBeforeExit?.call();
    await _startDetached(exeFile.path, const []);
    _exitApp();
    return DesktopInstallOutcome.restartingForUpdate;
  }

  Future<DesktopInstallOutcome> _installWindowsMsix(File msixFile) async {
    await _startDetached('cmd', ['/c', 'start', '', msixFile.path]);
    return DesktopInstallOutcome.openedExternalInstaller;
  }

  Future<DesktopInstallOutcome> _installWindowsZip(
    File zipFile, {
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    final exeFile = File(_executablePath);
    final appDir = exeFile.parent;
    if (!_isDirectoryWritable(appDir)) {
      await _startDetached('explorer.exe', ['/select,', zipFile.path]);
      return DesktopInstallOutcome.openedExternalInstaller;
    }

    final extractDir = Directory(p.join(workDir.path, 'extract'));
    await extractZipSecure(zipFile, extractDir);
    final bundleDir =
        _unwrapExecutableDir(extractDir, p.basename(exeFile.path));
    if (bundleDir == null) {
      throw const FileSystemException(
        'Update archive does not contain the Windows application binary',
      );
    }

    final scriptFile = File(p.join(workDir.path, 'apply_update.ps1'));
    await scriptFile.writeAsString(
      buildWindowsZipSwapScript(
        pid: _currentPid,
        stagedDirPath: bundleDir.path,
        targetDirPath: appDir.path,
        executablePath: exeFile.path,
        cleanupPath: workDir.path,
      ),
    );
    await onBeforeExit?.call();
    await _startDetached('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-File',
      scriptFile.path,
    ]);
    _exitApp();
    return DesktopInstallOutcome.restartingForUpdate;
  }

  Future<DesktopInstallOutcome> _installLinuxAppImage(
    File downloaded, {
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    await _runProcess('chmod', ['+x', downloaded.path]);
    final currentAppImage = (_environment['APPIMAGE'] ?? '').trim();
    if (currentAppImage.isEmpty ||
        !_isDirectoryWritable(File(currentAppImage).parent)) {
      await _startDetached('xdg-open', [downloaded.parent.path]);
      return DesktopInstallOutcome.openedExternalInstaller;
    }

    final scriptFile = File(p.join(workDir.path, 'apply_update.sh'));
    await scriptFile.writeAsString(
      buildLinuxReplaceFileScript(
        pid: _currentPid,
        stagedFilePath: downloaded.path,
        targetFilePath: currentAppImage,
        cleanupPath: workDir.path,
      ),
    );
    await _runProcess('chmod', ['+x', scriptFile.path]);
    await onBeforeExit?.call();
    await _startDetached('/bin/sh', [scriptFile.path]);
    _exitApp();
    return DesktopInstallOutcome.restartingForUpdate;
  }

  Future<DesktopInstallOutcome> _installLinuxPackage(
    File packageFile, {
    required String tool,
    required List<String> args,
  }) async {
    final result = await _runProcess('pkexec', [tool, ...args]);
    if (result.exitCode == 0) {
      return DesktopInstallOutcome.installedExternally;
    }
    final openRes = await _runProcess('xdg-open', [packageFile.path]);
    if (openRes.exitCode != 0) {
      throw ProcessException(
        tool,
        args,
        '${result.stderr}'.trim(),
        result.exitCode,
      );
    }
    return DesktopInstallOutcome.openedExternalInstaller;
  }

  Future<DesktopInstallOutcome> _installLinuxZip(
    File zipFile, {
    required Directory workDir,
    Future<void> Function()? onBeforeExit,
  }) async {
    final exeFile = File(_executablePath);
    final appDir = exeFile.parent;
    if (!_isDirectoryWritable(appDir)) {
      await _startDetached('xdg-open', [zipFile.parent.path]);
      return DesktopInstallOutcome.openedExternalInstaller;
    }

    final extractDir = Directory(p.join(workDir.path, 'extract'));
    await extractZipSecure(zipFile, extractDir);
    final bundleDir =
        _unwrapExecutableDir(extractDir, p.basename(exeFile.path));
    if (bundleDir == null) {
      throw const FileSystemException(
        'Update archive does not contain the Linux application binary',
      );
    }

    final scriptFile = File(p.join(workDir.path, 'apply_update.sh'));
    await scriptFile.writeAsString(
      buildLinuxBundleSwapScript(
        pid: _currentPid,
        stagedDirPath: bundleDir.path,
        targetDirPath: appDir.path,
        executablePath: exeFile.path,
        cleanupPath: workDir.path,
      ),
    );
    await _runProcess('chmod', ['+x', scriptFile.path]);
    await onBeforeExit?.call();
    await _startDetached('/bin/sh', [scriptFile.path]);
    _exitApp();
    return DesktopInstallOutcome.restartingForUpdate;
  }

  static Future<void> extractZipSecure(
      File zipFile, Directory targetDir) async {
    final zipPath = zipFile.path;
    final destPath = targetDir.path;
    await Isolate.run(() async {
      final bytes = await File(zipPath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      await Directory(destPath).create(recursive: true);
      for (final entry in archive.files) {
        final outputPath = p.normalize(p.join(destPath, entry.name));
        if (!p.isWithin(destPath, outputPath) && outputPath != destPath) {
          continue;
        }
        if (entry.isFile) {
          final out = File(outputPath);
          await out.parent.create(recursive: true);
          await out.writeAsBytes(entry.content as List<int>);
        } else {
          await Directory(outputPath).create(recursive: true);
        }
      }
    });
  }

  static Directory? _findAppBundle(Directory root) {
    for (final entity in root.listSync(followLinks: false)) {
      if (entity is Directory && entity.path.endsWith('.app')) {
        return entity;
      }
    }
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is Directory && entity.path.endsWith('.app')) {
        return entity;
      }
    }
    return null;
  }

  static bool _looksLikeValidMacApp(Directory appBundle) {
    final macOsDir = Directory(p.join(appBundle.path, 'Contents', 'MacOS'));
    if (!macOsDir.existsSync()) return false;
    return macOsDir.listSync().isNotEmpty;
  }

  static Directory? _unwrapExecutableDir(Directory extractDir, String exeName) {
    if (File(p.join(extractDir.path, exeName)).existsSync()) {
      return extractDir;
    }
    for (final entity in extractDir.listSync(followLinks: false)) {
      if (entity is Directory &&
          File(p.join(entity.path, exeName)).existsSync()) {
        return entity;
      }
    }
    return null;
  }

  static bool _isDirectoryWritable(Directory dir) {
    try {
      if (!dir.existsSync()) return false;
      final probe = File(
        p.join(
          dir.path,
          '.anymex_write_probe_${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      probe.writeAsStringSync('ok');
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  static String buildMacOsSwapScript({
    required int pid,
    required String stagedAppPath,
    required String targetAppPath,
    required String backupAppPath,
    required String cleanupPath,
  }) {
    final staged = _shQuote(stagedAppPath);
    final target = _shQuote(targetAppPath);
    final backup = _shQuote(backupAppPath);
    final cleanup = _shQuote(cleanupPath);
    return '''#!/bin/sh
set -u
i=0
while kill -0 $pid 2>/dev/null && [ \$i -lt 600 ]; do
  sleep 0.05
  i=\$((i + 1))
done
rm -rf $backup
swapped=0
if [ -e $target ] && command -v osascript >/dev/null 2>&1; then
  res=\$(/usr/bin/osascript -l JavaScript -e 'function run(a){ObjC.import("stdio");return \$.renamex_np(a[0],a[1],2)===0?"ok":"err";}' $staged $target 2>/dev/null || true)
  if [ "\$res" = "ok" ]; then
    swapped=1
  fi
fi
if [ "\$swapped" -eq 1 ]; then
  rm -rf $staged $cleanup
  xattr -dr com.apple.quarantine $target 2>/dev/null || true
  touch $target 2>/dev/null || true
  open -n $target
else
  if [ -e $target ]; then
    mv $target $backup || exit 1
  fi
  if mv $staged $target; then
    rm -rf $backup $cleanup
    xattr -dr com.apple.quarantine $target 2>/dev/null || true
    touch $target 2>/dev/null || true
    open -n $target
  else
    if [ -e $backup ]; then
      mv $backup $target || true
    fi
    exit 1
  fi
fi
''';
  }

  @visibleForTesting
  static String buildLinuxReplaceFileScript({
    required int pid,
    required String stagedFilePath,
    required String targetFilePath,
    required String cleanupPath,
  }) {
    final staged = _shQuote(stagedFilePath);
    final target = _shQuote(targetFilePath);
    final backup = _shQuote('$targetFilePath.bak');
    final cleanup = _shQuote(cleanupPath);
    return '''#!/bin/sh
set -u
i=0
while kill -0 $pid 2>/dev/null && [ \$i -lt 150 ]; do
  sleep 0.2
  i=\$((i + 1))
done
cp -f $target $backup 2>/dev/null || true
if mv -f $staged $target; then
  chmod +x $target
  rm -rf $backup $cleanup
  "$targetFilePath" >/dev/null 2>&1 &
else
  if [ -e $backup ]; then
    mv -f $backup $target || true
  fi
  exit 1
fi
''';
  }

  @visibleForTesting
  static String buildLinuxBundleSwapScript({
    required int pid,
    required String stagedDirPath,
    required String targetDirPath,
    required String executablePath,
    required String cleanupPath,
  }) {
    final staged = _shQuote(stagedDirPath);
    final target = _shQuote(targetDirPath);
    final exe = _shQuote(executablePath);
    final cleanup = _shQuote(cleanupPath);
    return '''#!/bin/sh
set -u
i=0
while kill -0 $pid 2>/dev/null && [ \$i -lt 150 ]; do
  sleep 0.2
  i=\$((i + 1))
done
cp -a $staged/. $target/
chmod +x $exe 2>/dev/null || true
rm -rf $cleanup
$exe >/dev/null 2>&1 &
''';
  }

  @visibleForTesting
  static String buildWindowsZipSwapScript({
    required int pid,
    required String stagedDirPath,
    required String targetDirPath,
    required String executablePath,
    required String cleanupPath,
  }) {
    final staged = _psQuote(stagedDirPath);
    final target = _psQuote(targetDirPath);
    final exe = _psQuote(executablePath);
    final cleanup = _psQuote(cleanupPath);
    return '''
\$ErrorActionPreference = 'Stop'
for (\$i = 0; \$i -lt 150; \$i++) {
  if (-not (Get-Process -Id $pid -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 200
}
Copy-Item -Path (Join-Path $staged '*') -Destination $target -Recurse -Force
Remove-Item -Path $cleanup -Recurse -Force -ErrorAction SilentlyContinue
Start-Process -FilePath $exe
''';
  }

  static String _shQuote(String s) => "'${s.replaceAll("'", r"'\''")}'";
  static String _psQuote(String s) => "'${s.replaceAll("'", "''")}'";
}
