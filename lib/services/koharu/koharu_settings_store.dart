import 'dart:convert';
import 'dart:io';

import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/utils/app_directories.dart';
import 'package:path/path.dart' as p;

/// Persists [KoharuSettings] atomically as JSON inside `~/Documents/AnymeX/koharu_integration.json`
/// so existing Isar databases and backups remain untouched and Better Koharu can also read it.
class KoharuSettingsStore {
  KoharuSettingsStore({
    this.baseDirectoryResolver,
    bool Function(String path)? directoryExists,
  }) : _directoryExists =
            directoryExists ?? ((path) => Directory(path).existsSync());

  final Future<Directory?> Function()? baseDirectoryResolver;
  final bool Function(String path) _directoryExists;

  static const _fileName = 'koharu_integration.json';

  static Future<Directory> resolveAnymexRootDir() async {
    final docs = await getAppDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'AnymeX'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File?> _settingsFile() async {
    final dir = baseDirectoryResolver != null
        ? await baseDirectoryResolver!()
        : await resolveAnymexRootDir();
    if (dir == null) return null;
    return File(p.join(dir.path, _fileName));
  }

  Future<KoharuSettings> load() async {
    try {
      final file = await _settingsFile();
      if (file == null || !await file.exists()) {
        return const KoharuSettings();
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return const KoharuSettings();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final loaded = KoharuSettings.fromJson(decoded);
        final migrated = _migrateLegacyGcpPaths(loaded);
        if (!identical(migrated, loaded)) {
          try {
            await save(migrated);
          } catch (_) {}
        }
        return migrated;
      }
    } catch (_) {}
    return const KoharuSettings();
  }

  KoharuSettings _migrateLegacyGcpPaths(KoharuSettings settings) {
    if (!Platform.isMacOS) return settings;
    var nextAppPath = settings.koharuAppPath;
    var nextAppSupport = settings.appSupportDirectory;
    var nextProjects = settings.projectsDirectory;
    var changed = false;

    const legacyApp = '/Applications/Better Koharu GCP.app';
    const mergedApp = '/Applications/Better Koharu.app';
    if (nextAppPath.trim() == legacyApp &&
        !_directoryExists(legacyApp) &&
        _directoryExists(mergedApp)) {
      nextAppPath = mergedApp;
      changed = true;
    }
    if (nextAppSupport.contains('Koharu.Better.GCP') &&
        !_directoryExists(nextAppSupport)) {
      final candidate =
          nextAppSupport.replaceAll('Koharu.Better.GCP', 'Koharu.Better');
      if (_directoryExists(candidate)) {
        nextAppSupport = candidate;
        changed = true;
      }
    }
    if (nextProjects.contains('Koharu.Better.GCP') &&
        !_directoryExists(nextProjects)) {
      final candidate =
          nextProjects.replaceAll('Koharu.Better.GCP', 'Koharu.Better');
      if (_directoryExists(candidate)) {
        nextProjects = candidate;
        changed = true;
      }
    }
    if (!changed) return settings;
    return settings.copyWith(
      koharuAppPath: nextAppPath,
      appSupportDirectory: nextAppSupport,
      projectsDirectory: nextProjects,
    );
  }

  Future<void> save(KoharuSettings settings) async {
    final file = await _settingsFile();
    if (file == null) return;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(settings.toPrettyJson(), flush: true);
    await tmp.rename(file.path);
  }
}
