import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

class KoharuSettingsPage extends StatefulWidget {
  const KoharuSettingsPage({super.key});

  @override
  State<KoharuSettingsPage> createState() => _KoharuSettingsPageState();
}

class _KoharuSettingsPageState extends State<KoharuSettingsPage> {
  @override
  void initState() {
    super.initState();
    KoharuController.to.refreshConfig();
  }

  @override
  Widget build(BuildContext context) {
    final koharu = KoharuController.to;
    final cs = Theme.of(context).colorScheme;

    return AnymeXScaffold(
      showHeader: true,
      headerTitle: 'Better Koharu Settings',
      body: Builder(
        builder: (ctx) => Obx(() {
          final s = koharu.settings.value;
          final cfg = koharu.appConfig.value;

          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              AnymeXHeaderScope.of(ctx) + 8,
              16,
              36,
            ),
            children: [
              SwitchListTile(
                title: const Text('Enable Better Koharu Integration'),
                subtitle: const Text(
                  'Live .khr reading, sending chapters/pages, and library sync',
                ),
                value: s.enabled,
                onChanged: (v) => koharu.updateSettings(s.copyWith(enabled: v)),
              ),
              const Divider(),
              _sectionTitle('Paths & Auto-Detection', cs),
              ListTile(
                leading: const Icon(Icons.apps_rounded),
                title: const Text('Better Koharu App'),
                subtitle: Text(s.resolvedKoharuAppPath),
                trailing: const Icon(Icons.folder_open_rounded),
                onTap: () async {
                  final picked = await FilePicker.platform.getDirectoryPath(
                    dialogTitle: 'Select Better Koharu.app',
                  );
                  if (picked != null && picked.isNotEmpty) {
                    await koharu.updateSettings(
                      s.copyWith(koharuAppPath: picked),
                    );
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.folder_special_outlined),
                title: const Text('Projects Directory (.khr)'),
                subtitle: Text(s.resolvedProjectsDirectory),
                trailing: const Icon(Icons.folder_open_rounded),
                onTap: () async {
                  final picked = await FilePicker.platform.getDirectoryPath(
                    dialogTitle: 'Select Koharu Projects Directory',
                  );
                  if (picked != null && picked.isNotEmpty) {
                    await koharu.updateSettings(
                      s.copyWith(projectsDirectory: picked),
                    );
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.storage_rounded),
                title: const Text('App Support Directory'),
                subtitle: Text(s.resolvedAppSupportDirectory),
                trailing: const Icon(Icons.folder_open_rounded),
                onTap: () async {
                  final picked = await FilePicker.platform.getDirectoryPath(
                    dialogTitle: 'Select Koharu App Support Directory',
                  );
                  if (picked != null && picked.isNotEmpty) {
                    await koharu.updateSettings(
                      s.copyWith(appSupportDirectory: picked),
                    );
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.tune_rounded),
                title: const Text('config.toml Path'),
                subtitle: Text(s.resolvedConfigTomlPath),
                trailing: const Icon(Icons.file_open_outlined),
                onTap: () async {
                  final picked = await FilePicker.platform.pickFiles(
                    dialogTitle: 'Select Koharu config.toml',
                  );
                  final path = picked?.files.single.path;
                  if (path != null && path.isNotEmpty) {
                    await koharu.updateSettings(
                      s.copyWith(configTomlPath: path),
                    );
                  }
                },
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: OutlinedButton.icon(
                  onPressed: () async {
                    await koharu.updateSettings(
                      s.copyWith(
                        koharuAppPath: '',
                        projectsDirectory: '',
                        appSupportDirectory: '',
                        configTomlPath: '',
                      ),
                    );
                    successSnackBar('Reset paths to auto-detected defaults.');
                  },
                  icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                  label: const Text('Auto-Detect Paths'),
                ),
              ),
              const Divider(),
              _sectionTitle('Sync & Export Output', cs),
              ListTile(
                leading: const Icon(Icons.library_books_outlined),
                title: const Text('Sync Output Destination'),
                subtitle: Text(switch (s.outputDestination) {
                  KoharuOutputDestination.defaultLocalLibrary =>
                    'Default AnymeX Local Manga Folder',
                  KoharuOutputDestination.dedicatedLocalFolder =>
                    'Dedicated Folder (AnymeX/koharu_translated)',
                  KoharuOutputDestination.customFolder =>
                    s.customOutputDirectory.isEmpty
                        ? 'Custom Folder (unset)'
                        : s.customOutputDirectory,
                }),
                onTap: () async {
                  final chosen =
                      await showModalBottomSheet<KoharuOutputDestination>(
                    context: context,
                    builder: (ctx) => SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final dest in KoharuOutputDestination.values)
                            RadioListTile<KoharuOutputDestination>(
                              value: dest,
                              groupValue: s.outputDestination,
                              title: Text(switch (dest) {
                                KoharuOutputDestination.defaultLocalLibrary =>
                                  'Default Local Manga Folder',
                                KoharuOutputDestination.dedicatedLocalFolder =>
                                  'Dedicated Koharu Translated Folder',
                                KoharuOutputDestination.customFolder =>
                                  'Custom Output Directory',
                              }),
                              onChanged: (v) => Navigator.of(ctx).pop(v),
                            ),
                        ],
                      ),
                    ),
                  );
                  if (chosen != null) {
                    await koharu.updateSettings(
                      s.copyWith(outputDestination: chosen),
                    );
                  }
                },
              ),
              if (s.outputDestination == KoharuOutputDestination.customFolder)
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: const Text('Custom Output Directory'),
                  subtitle: Text(
                    s.customOutputDirectory.isEmpty
                        ? 'Tap to pick folder'
                        : s.customOutputDirectory,
                  ),
                  onTap: () async {
                    final picked = await FilePicker.platform.getDirectoryPath(
                      dialogTitle: 'Select Custom Output Directory',
                    );
                    if (picked != null && picked.isNotEmpty) {
                      await koharu.updateSettings(
                        s.copyWith(customOutputDirectory: picked),
                      );
                    }
                  },
                ),
              SwitchListTile(
                title: const Text('Export as .CBZ Archive'),
                subtitle: const Text(
                  'Pack synced pages into a single .cbz (off = chapter image folder)',
                ),
                value: s.exportAsCbz,
                onChanged: (v) =>
                    koharu.updateSettings(s.copyWith(exportAsCbz: v)),
              ),
              ListTile(
                leading: const Icon(Icons.image_outlined),
                title: const Text('Export Image Format'),
                subtitle: Text(s.exportImageFormat.name.toUpperCase()),
                trailing: SegmentedButton<KoharuExportImageFormat>(
                  segments: const [
                    ButtonSegment(
                      value: KoharuExportImageFormat.png,
                      label: Text('PNG'),
                    ),
                    ButtonSegment(
                      value: KoharuExportImageFormat.jpeg,
                      label: Text('JPEG'),
                    ),
                  ],
                  selected: {s.exportImageFormat},
                  onSelectionChanged: (sel) => koharu.updateSettings(
                    s.copyWith(exportImageFormat: sel.first),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.visibility_outlined),
                title: const Text('Watched Export Folder'),
                subtitle: Text(
                  s.watchedExportDirectory.isEmpty
                      ? 'Not configured (optional manual sync folder)'
                      : s.watchedExportDirectory,
                ),
                trailing: const Icon(Icons.folder_open_rounded),
                onTap: () async {
                  final picked = await FilePicker.platform.getDirectoryPath(
                    dialogTitle: 'Select Watched Export Folder',
                  );
                  if (picked != null && picked.isNotEmpty) {
                    await koharu.updateSettings(
                      s.copyWith(watchedExportDirectory: picked),
                    );
                  }
                },
              ),
              const Divider(),
              _sectionTitle('Behavior & Cache', cs),
              SwitchListTile(
                title: const Text('Auto-Watch Disk for Koharu Changes'),
                subtitle: const Text(
                  'Refresh projects & live OPEN lock status automatically',
                ),
                value: s.autoWatchDisk,
                onChanged: (v) =>
                    koharu.updateSettings(s.copyWith(autoWatchDisk: v)),
              ),
              SwitchListTile(
                title: const Text('Show Koharu Badges in Library & Details'),
                value: s.showLibraryBadges,
                onChanged: (v) =>
                    koharu.updateSettings(s.copyWith(showLibraryBadges: v)),
              ),
              SwitchListTile(
                title: const Text('Auto-Open Better Koharu After Sending'),
                value: s.autoOpenKoharuOnSend,
                onChanged: (v) =>
                    koharu.updateSettings(s.copyWith(autoOpenKoharuOnSend: v)),
              ),
              SwitchListTile(
                title: const Text('Skip Duplicate Pages on Send'),
                subtitle: const Text('Uses blake3 content hashes'),
                value: s.skipDuplicatePagesOnSend,
                onChanged: (v) => koharu.updateSettings(
                  s.copyWith(skipDuplicatePagesOnSend: v),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.cleaning_services_outlined),
                title: const Text('Clear Koharu Native Render Cache'),
                subtitle: const Text('Force re-rendering cached .khr PNGs'),
                onTap: () async {
                  await koharu.nativeReader.clearRenderCache();
                  successSnackBar('Cleared Koharu render cache.');
                },
              ),
              if (cfg != null) ...[
                const Divider(),
                _sectionTitle('Detected Koharu Pipeline (config.toml)', cs),
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 16),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainer.opaque(0.5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _kv('Provider', cfg.translationProvider),
                      _kv('Model', cfg.translationModel),
                      _kv('Target Language', cfg.targetLanguage),
                      _kv('Detector', cfg.detectionDisplayLabel),
                      _kv('Recognizer (OCR)', cfg.ocrDisplayLabel),
                      _kv('Inpainting', cfg.inpaintingDisplayLabel),
                      _kv('Fonts', cfg.fontFamilies.join(', ')),
                    ],
                  ),
                ),
              ],
            ],
          );
        }),
      ),
    );
  }

  Widget _sectionTitle(String text, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: cs.primary,
        ),
      ),
    );
  }

  Widget _kv(String k, String? v) {
    if (v == null || v.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text('$k: $v', style: const TextStyle(fontSize: 12.5)),
    );
  }
}
