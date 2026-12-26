import 'dart:async';
import 'dart:io';

import 'package:anymex/database/isar_models/custom_list.dart';
import 'package:anymex/database/isar_models/key_value.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/database/isar_models/daily_activity.dart';
import 'package:anymex/database/isar_models/media_stats.dart';
import 'package:anymex/services/crash_detector.dart';
import 'package:anymex/services/extensions/default_mihon_repos_seeder.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    hide isar;
import 'package:anymex/widgets/common/cloudflare_webview.dart';
import 'package:isar_community/isar.dart';
import 'package:get/get.dart';
import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/services/browser/native_headless_webview_bridge.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../widgets/non_widgets/snackbar.dart';
import '../main.dart';
import 'package:anymex/utils/app_directories.dart';

class Database {
  Isar _openIsar(Directory dir) {
    return Isar.openSync(
      [
        ...AnymeXExtensionBridge.isarSchema,
        KeyValueSchema,
        OfflineMediaSchema,
        CustomListSchema,
        DailyActivitySchema,
        MediaStatsSchema
      ],
      directory: dir.path,
      name: 'AnymeX',
      inspector: true,
    );
  }

  Future<void> init() async {
    Directory? dir;
    try {
      final existingInstance = Isar.getInstance('AnymeX');
      if (existingInstance != null && existingInstance.isOpen) {
        isar = existingInstance;
      } else {
        dir = await getDatabaseDirectory();
        isar = _openIsar(dir!);
      }
    } catch (e) {
      Logger.e('Primary Isar open failed: $e. Attempting lock recovery...');
      try {
        dir = await getDatabaseDirectory();
        await _deleteLockFiles(dir!);
        final existingInstance = Isar.getInstance('AnymeX');
        if (existingInstance != null && existingInstance.isOpen) {
          isar = existingInstance;
        } else {
          isar = _openIsar(dir);
        }
      } catch (e2) {
        Logger.e(
            'Lock recovery failed: $e2. Creating backup before recovery...');
        try {
          dir = await getDatabaseDirectory();
          final dbFile = File(path.join(dir!.path, 'AnymeX.isar'));
          if (await dbFile.exists()) {
            final backupPath = path.join(
              dir.path,
              'AnymeX.isar.corrupted_bak_${DateTime.now().millisecondsSinceEpoch}',
            );
            try {
              await dbFile.rename(backupPath);
            } catch (_) {}
          }
          await _deleteLockFiles(dir);
          isar = _openIsar(dir);
        } catch (e3) {
          rethrow;
        }
      }
    }

    try {
      final isBridgeBlocked = await CrashDetector.checkBridgeBlocked();
      if (isBridgeBlocked) {
        await CrashDetector.quarantineRuntimeHostApkIfBlocked();
        Logger.w(
          'Skipped Runtime Host auto-initialization because the previous session crashed during bridge loading.',
          'BRIDGE_GUARD',
        );
        await Logger.flush();
      } else {
        await CrashDetector.markBridgeLoadStart();
        Logger.i('Initializing AnymeXExtensionBridge...', 'BRIDGE_INIT');
        await Logger.flush();
      }
      final networkManager = Get.put(NetworkManager());
      NativeHeadlessWebViewBridge.init();
      AnymeXRuntimeBridge.onBridgeInitialized = () async {
        await networkManager.syncBridgeNetworkState();
      };
      AnymeXRuntimeBridge.onEnsureCookiesForUrl = (url) async {
        await networkManager.syncWebViewCookiesForUrl(url);
      };
      AnymeXRuntimeBridge.onRefreshCookiesOnCloudflare = (url) async {
        return await networkManager.refreshCookiesAfterCloudflare(url);
      };
      try {
        await AnymeXExtensionBridge.init(
          isarInstance: isar,
          http: networkManager.compatibleClient,
          getDirectory: ({
            String? subPath,
            bool useCustomPath = false,
            bool useSystemPath = false,
          }) async {
            final d = Directory(path.join(dir!.path, subPath ?? ''));

            if (!await d.exists()) {
              await d.create(recursive: true);
            }

            return d;
          },
        );
      } finally {
        if (!isBridgeBlocked) {
          await CrashDetector.markBridgeLoadComplete();
        }
      }
      await networkManager.syncBridgeNetworkState();
      unawaited(DefaultMihonReposSeeder.ensureSeeded());
      AnymeXExtensionBridge.onLog = (log, show) {
        if (show) {
          snackBar(log);
        }
        print(log);
      };
      AnymeXRuntimeBridge.onSolveCloudflare = (url) async {
        if (Get.context == null) return false;
        final solved = await Get.to<bool>(
          () => CloudflareBypassWebView(
            url: url,
            autoCloseOnClearance: true,
          ),
          fullscreenDialog: true,
        );
        return solved ?? false;
      };
    } catch (e) {
      await CrashDetector.markBridgeLoadComplete();
      Logger.e(e.toString(), loggerName: 'BRIDGE_INIT');
      await Logger.flush();
    }
  }

  Future<void> _deleteLockFiles(Directory dir) async {
    for (final name in const ['AnymeX.isar.lock', 'AnymeX.isar-lck']) {
      final lockFile = File(path.join(dir.path, name));
      try {
        if (await lockFile.exists()) await lockFile.delete();
      } catch (_) {}
    }
  }

  Future<bool> requestPermission() async {
    Permission permission = Permission.manageExternalStorage;
    if (Platform.isAndroid) {
      if (await permission.isGranted) {
        return true;
      } else {
        final result = await permission.request();
        if (result == PermissionStatus.granted) {
          return true;
        }
        return false;
      }
    }
    return true;
  }

  Future<Directory?> getDatabaseDirectory() async {
    // On macOS the database must not live in ~/Documents. When iCloud
    // "Desktop & Documents Folders" sync is on, macOS reclaims space by
    // evicting inactive files to dataless placeholders (`ls -lO` reports them
    // as `compressed,dataless`). libmdbx memory-maps its file and cannot map a
    // placeholder, so the open below throws, the recovery path treats a
    // perfectly good database as corrupt, and the app comes up to a grey
    // screen that no relaunch clears. Application Support is app-private and
    // never synced, so it is never evicted. iOS keeps Documents, where the
    // database stays reachable through the Files app.
    final dir = Platform.isMacOS
        ? await getApplicationSupportDirectory()
        : await getAppDocumentsDirectory();

    if (Platform.isMacOS) {
      await _migrateLegacyMacosDatabase(dir);
      return dir;
    }
    if (Platform.isAndroid || Platform.isIOS) {
      return dir;
    }
    String dbDir = path.join(dir.path, 'AnymeX', 'databases');
    await Directory(dbDir).create(recursive: true);
    return Directory(dbDir);
  }

  /// One-shot migration for macOS installs whose Isar database still sits in
  /// ~/Documents. Only the Isar files move to Application Support so iCloud
  /// Desktop & Documents cannot evict them to dataless placeholders.
  ///
  /// The `~/Documents/AnymeX` folder (Runtime, Extensions, local library,
  /// mpv.conf, Koharu files) must remain in ~/Documents because RuntimePaths,
  /// LocalLibraryPaths, Aidoku/Shosetsu, shaders, and Koharu integration all
  /// read from there. If an earlier build moved known AnymeX support folders
  /// into `Application Support/.../AnymeX`, move them back and keep the empty
  /// sentinel directory so stock AnymeX builds won't re-trigger the move.
  Future<void> _migrateLegacyMacosDatabase(Directory newDir) async {
    try {
      final legacyDir = await getAppDocumentsDirectory();
      await migrateMacosDatabaseDirectories(
        legacyDir: legacyDir,
        newDir: newDir,
      );
    } catch (e) {
      Logger.e('macOS database migration skipped: $e');
    }
  }

  static const List<String> _macosDocumentsSupportDirs = [
    'Runtime',
    'Extensions',
    'ExtensionSettings',
    'Aidoku',
    'Shosetsu',
    'local',
    'koharu_translated',
  ];

  static const List<String> _macosDocumentsSupportFiles = [
    'koharu_integration.json',
    'mpv.conf',
  ];

  static Future<void> migrateMacosDatabaseDirectories({
    required Directory legacyDir,
    required Directory newDir,
  }) async {
    if (legacyDir.path == newDir.path) return;

    for (final name in const [
      'AnymeX.isar',
      'AnymeX.isar-lck',
      'AnymeX.isar.lock',
    ]) {
      await _moveAcross(
        File(path.join(legacyDir.path, name)),
        File(path.join(newDir.path, name)),
      );
    }

    final legacySupport = Directory(path.join(legacyDir.path, 'AnymeX'));
    final newSupport = Directory(path.join(newDir.path, 'AnymeX'));

    if (await newSupport.exists()) {
      for (final dirName in _macosDocumentsSupportDirs) {
        final misplacedDir = Directory(path.join(newSupport.path, dirName));
        if (!await misplacedDir.exists()) continue;

        final targetDir = Directory(path.join(legacySupport.path, dirName));
        final entities = await misplacedDir
            .list(recursive: true, followLinks: false)
            .toList();
        for (final entity in entities) {
          if (entity is! File) continue;
          final relative = path.relative(entity.path, from: misplacedDir.path);
          await _moveAcross(entity, File(path.join(targetDir.path, relative)));
        }
        await _deleteIfEmptyRecursive(misplacedDir);
      }

      for (final fileName in _macosDocumentsSupportFiles) {
        await _moveAcross(
          File(path.join(newSupport.path, fileName)),
          File(path.join(legacySupport.path, fileName)),
        );
      }
    } else if (await legacySupport.exists()) {
      // Keep an empty sentinel directory so unpatched stock AnymeX.app builds
      // see `!newSupport.exists() == false` and leave ~/Documents/AnymeX intact.
      await newSupport.create(recursive: true);
    }
  }

  static Future<void> _deleteIfEmptyRecursive(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      final children = await dir.list(followLinks: false).toList();
      for (final child in children) {
        if (child is Directory) {
          await _deleteIfEmptyRecursive(child);
        }
      }
      if ((await dir.list(followLinks: false).toList()).isEmpty) {
        await dir.delete();
      }
    } catch (_) {}
  }

  /// Copies [from] to [to] and only then removes [from].
  ///
  /// The copy is what forces iCloud to materialize a dataless placeholder: a
  /// plain rename would carry the placeholder out of the sync root, where its
  /// contents can no longer be fetched. A failed or short copy leaves the
  /// legacy file exactly where it was.
  static Future<void> _moveAcross(File from, File to) async {
    try {
      if (!await from.exists() || await to.exists()) return;
      await to.parent.create(recursive: true);
      await from.copy(to.path);
      if (await to.length() != await from.length()) {
        try {
          await to.delete();
        } catch (_) {}
        return;
      }
      await from.delete();
    } catch (_) {
      // Leave the legacy copy in place; the migration retries next launch.
    }
  }

  Future<Isar> initDB(String? path, {bool inspector = false}) async {
    return isar;
  }
}
