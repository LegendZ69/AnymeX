import 'package:anymex/utils/logger.dart';
import 'package:anymex_extension_runtime_bridge/AnymeXBridge.dart';
import 'package:anymex_extension_runtime_bridge/ExtensionManager.dart';
import 'package:anymex_extension_runtime_bridge/Extensions/Extensions.dart';
import 'package:anymex_extension_runtime_bridge/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/Settings/KvStore.dart';
import 'package:get/get.dart';

class DefaultMihonExtensionMeta {
  final String pkgName;
  final String iconUrl;
  final String version;

  const DefaultMihonExtensionMeta({
    required this.pkgName,
    required this.iconUrl,
    required this.version,
  });
}

class DefaultMihonReposSeeder {
  static const String _seedKey = 'better_anymex_seeded_mihon_repos_v2';

  static const List<String> defaultMangaRepos = [
    'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
    'https://raw.githubusercontent.com/mojuru/cursed-manga-repo/repo/index.pb',
    'https://raw.githubusercontent.com/FelipeGFA/extensoes/refs/heads/repo/index.pb',
    'https://raw.githubusercontent.com/itsme-arty/its-me-extensions-repo/main/repo/index.min.json',
    'https://raw.githubusercontent.com/LittleSurvival/copymanga-copy20/repo/index.min.json',
    'https://raw.githubusercontent.com/Kareadita/tach-extension/repo/index.min.json',
    'https://raw.githubusercontent.com/Suwayomi/tachiyomi-extension/repo/index.pb',
    'https://raw.githubusercontent.com/Nyora-Manga/nyora-mihon/main/index.min.json',
  ];

  static const List<DefaultMihonExtensionMeta> preinstalledExtensionMeta = [
    DefaultMihonExtensionMeta(
      pkgName: 'eu.kanade.tachiyomi.extension.all.nyoralocal',
      iconUrl:
          'https://raw.githubusercontent.com/Nyora-Manga/nyora-mihon/main/icon/eu.kanade.tachiyomi.extension.all.nyoralocal.png',
      version: '1.6.19',
    ),
    DefaultMihonExtensionMeta(
      pkgName: 'eu.kanade.tachiyomi.extension.all.nyoralocal18',
      iconUrl:
          'https://raw.githubusercontent.com/Nyora-Manga/nyora-mihon/main/icon/eu.kanade.tachiyomi.extension.all.nyoralocal18.png',
      version: '1.6.19',
    ),
    DefaultMihonExtensionMeta(
      pkgName: 'eu.kanade.tachiyomi.extension.zh.copymanga',
      iconUrl:
          'https://raw.githubusercontent.com/LittleSurvival/copymanga-copy20/repo/icon/eu.kanade.tachiyomi.extension.zh.copymanga.png',
      version: '1.6.89',
    ),
    DefaultMihonExtensionMeta(
      pkgName: 'eu.kanade.tachiyomi.extension.all.kavita',
      iconUrl:
          'https://raw.githubusercontent.com/Kareadita/tach-extension/repo/icon/eu.kanade.tachiyomi.extension.all.kavita.png',
      version: '1.6.31',
    ),
    DefaultMihonExtensionMeta(
      pkgName: 'eu.kanade.tachiyomi.extension.all.tachidesk',
      iconUrl:
          'https://cdn.jsdelivr.net/gh/suwayomi/tachiyomi-extension@main/src/all/tachidesk/res/mipmap-xhdpi/ic_launcher.png',
      version: '1.6.34',
    ),
  ];

  static Future<int> ensureSeeded({bool force = false}) async {
    if (!Get.isRegistered<ExtensionManager>()) return 0;

    for (final meta in preinstalledExtensionMeta) {
      final iconKey = 'desktop_ext_icon_${meta.pkgName}';
      final verKey = 'desktop_ext_version_${meta.pkgName}';
      final existingIcon = getVal<String>(iconKey);
      if (existingIcon == null || existingIcon.isEmpty) {
        setVal(iconKey, meta.iconUrl);
      }
      final existingVer = getVal<String>(verKey);
      if (existingVer == null || existingVer.isEmpty) {
        setVal(verKey, meta.version);
      }
    }

    if (!force && (getVal<bool>(_seedKey) ?? false)) {
      return 0;
    }

    final em = Get.find<ExtensionManager>();
    if (!await AnymeXRuntimeBridge.isLoaded()) {
      await AnymeXRuntimeBridge.checkAndInitialize();
      if (await AnymeXRuntimeBridge.isLoaded()) {
        await em.onRuntimeBridgeInitialization();
      }
    }

    final manager = em.findById('aniyomi-desktop') ?? em.findById('aniyomi');
    if (manager == null) {
      Logger.w(
        'DefaultMihonReposSeeder: Aniyomi/Mihon extension manager not ready yet.',
        'MIHON_SEED',
      );
      return 0;
    }

    final existingRepos = manager.getReposRx(ItemType.manga).value;
    int added = 0;
    for (final url in defaultMangaRepos) {
      final alreadyPresent = existingRepos
          .any((r) => Extension.isMatchingRepoUrl(r.url, url));
      if (alreadyPresent) continue;
      try {
        await manager.addRepo(url, ItemType.manga);
        added++;
        Logger.i('Seeded Mihon/Tachiyomi manga repo: $url', 'MIHON_SEED');
      } catch (e) {
        Logger.w('Failed to seed Mihon repo $url: $e', 'MIHON_SEED');
      }
    }

    setVal(_seedKey, true);
    try {
      await manager.fetchInstalledMangaExtensions();
    } catch (e) {
      Logger.w(
        'Failed to refresh installed Mihon extensions after seeding: $e',
        'MIHON_SEED',
      );
    }
    return added;
  }
}
