import 'dart:io';

import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/screens/other_features.dart';
import 'package:anymex/screens/settings/sub_settings/contributors/contributors.dart';
import 'package:anymex/screens/settings/sub_settings/settings_donation.dart';
import 'package:anymex/screens/settings/sub_settings/version_history_page.dart';
import 'package:anymex/screens/settings/sub_settings/widgets/about_deps.dart';
import 'package:anymex/services/app_update/desktop_source_updater.dart';
import 'package:anymex/services/app_update/github_update_service.dart';
import 'package:anymex/utils/app_build_info.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/utils/updater.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/common/policy_sheet.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_animated_logo.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:iconsax/iconsax.dart';
import 'package:package_info_plus/package_info_plus.dart' show PackageInfo;
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';

Future<void> launchUrlHelper(String link) async {
  final url = Uri.parse(link);
  if (await canLaunchUrl(url)) {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  } else {
    throw 'Could not launch $link';
  }
}

class _ForkInfo {
  final String name;
  final String description;
  final String repoUrl;
  final String devName;
  final String devAvatarUrl;
  final String devProfileUrl;
  final String? discordUrl;

  const _ForkInfo({
    required this.name,
    required this.description,
    required this.repoUrl,
    required this.devName,
    required this.devAvatarUrl,
    required this.devProfileUrl,
    this.discordUrl,
  });
}

List<_ForkInfo> _forks = [
  _ForkInfo(
    name: 'NyanTV',
    description: Get.context!.l10n.anymexForkOptimisedForTv,
    repoUrl: 'https://github.com/NyanTV/NyanTV',
    devName: 'hoemotion',
    devAvatarUrl: 'https://avatars.githubusercontent.com/u/86238378?v=4',
    devProfileUrl: 'https://github.com/hoemotion',
    discordUrl: 'https://discord.gg/WWCdh2NpUv',
  ),
];

class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnymeXScaffold(
      showHeader: true,
      headerTitle: context.l10n.about,
      body: Builder(
        builder: (ctx) => SuperListView(
                  padding: const EdgeInsets.fromLTRB(16.0, 0, 16.0, 30.0),
                  children: [
                    SizedBox(height: AnymeXHeaderScope.of(ctx)),
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Column(
                          children: [
                            const SizedBox(height: 40),
                            Container(
                              width: double.infinity,
                              margin:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainer
                                    .opaque(0.5),
                                borderRadius: BorderRadius.circular(16),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black
                                        .opaque(0.1, iReallyMeanIt: true),
                                    blurRadius: 10,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Column(
                                children: [
                                  const SizedBox(height: 50),
                                  FutureBuilder<PackageInfo>(
                                    future: PackageInfo.fromPlatform(),
                                    builder: (context, snapshot) {
                                      final settings = Get.find<Settings>();
                                      final rawVer = snapshot.hasData
                                          ? snapshot.data!.version
                                          : '';
                                      final version = snapshot.hasData
                                          ? '${snapshot.data!.version}+${snapshot.data!.buildNumber}'
                                          : '';
                                      final commit = snapshot.hasData
                                          ? AppBuildInfo.effectiveInstalledCommit(
                                              appVersion: rawVer,
                                              settingsCommitSha: settings
                                                  .installedCommitSha.value,
                                              settingsCommitVersion: settings
                                                  .installedCommitVersion.value,
                                            )
                                          : null;
                                      final branch =
                                          AppBuildInfo.resolveLocalGitBranch();
                                      final subParts = <String>[
                                        if (commit != null)
                                          AppBuildInfo.shortSha(commit),
                                        if (branch != null) branch,
                                      ];
                                      return ProfileInfo(
                                        username: "Better AnymeX",
                                        version: "v$version",
                                        subtitle: subParts.join(' · '),
                                      );
                                    },
                                  ),
                                  InfoCard(
                                    onTap: () async {
                                      await launchUrlHelper(
                                          'https://github.com/RyanYuuki');
                                    },
                                    leading: const CircleAvatar(
                                      backgroundImage: NetworkImage(
                                          'https://avatars.githubusercontent.com/u/108048963?s=400&u=7f67531c27c5ebbbcde943f9576a0bfdb98909c8&v=4'),
                                    ),
                                    title: context.l10n.developer,
                                    subtitle: context.l10n.ryanyuuki,
                                    trailing: IconButton(
                                      onPressed: () async {
                                        await launchUrlHelper(
                                            'https://github.com/RyanYuuki');
                                      },
                                      icon: const Icon(Iconsax.code5),
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        Positioned(
                          top: -5,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: Container(
                                width: 90,
                                height: 90,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: theme.colorScheme.primary,
                                    width: 3,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black
                                          .opaque(0.2, iReallyMeanIt: true),
                                      blurRadius: 10,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: const AnymeXAnimatedLogo(
                                  size: 70,
                                  autoPlay: true,
                                )),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                          color: context.colors.surfaceContainer.opaque(0.5),
                          borderRadius: BorderRadius.circular(12)),
                      child: CustomSection(
                        icon: Iconsax.link_circle,
                        title: context.l10n.social,
                        subtitle:
                            context.l10n.joinUsForDroppingFeedbackOr,
                        items: [
                          CustomListTile(
                            onTap: () async {
                              await launchUrlHelper(
                                  Get.find<Settings>().telegramUrl.value);
                            },
                            leading:
                                const Icon(HugeIcons.strokeRoundedTelegram),
                            title: context.l10n.telegram,
                          ),
                          CustomListTile(
                            onTap: () async {
                              await launchUrlHelper(
                                  Get.find<Settings>().discordUrl.value);
                            },
                            leading: const Icon(HugeIcons.strokeRoundedDiscord),
                            title: context.l10n.discord,
                          ),
                          CustomListTile(
                            onTap: () async {
                              await launchUrlHelper(
                                  'https://www.reddit.com/r/AnymeX_/');
                            },
                            leading: const Icon(HugeIcons.strokeRoundedReddit),
                            title: context.l10n.reddit,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainer.opaque(0.5),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: CustomSection(
                        icon: Iconsax.code_circle,
                        title: context.l10n.development,
                        subtitle: context.l10n.exploreTheProjectAndContribute,
                        items: [
                          CustomListTile(
                            onTap: () async {
                              await launchUrlHelper(
                                  'https://github.com/RyanYuuki/AnymeX');
                            },
                            leading: const Icon(HugeIcons.strokeRoundedGithub),
                            title: context.l10n.github,
                            subtitle: context.l10n.viewSourceCodeOnGithub,
                          ),
                          CustomListTile(
                            onTap: () {
                              navigate(() => const ContributorsPage());
                            },
                            leading: const Icon(Icons.group_rounded),
                            title: context.l10n.contributors,
                            subtitle: context.l10n.seePeopleWhoContributedToAnymex,
                          ),
                          CustomListTile(
                            onTap: () {
                              navigate(() => const SettingsDonation());
                            },
                            leading: const Icon(Icons.favorite_rounded,
                                color: Colors.pinkAccent),
                            title: context.l10n.supportAnymex,
                            subtitle:
                                context.l10n.donateViaUpiOrPaypalTo,
                          ),
                          CustomListTile(
                            onTap: () async {
                              await launchUrlHelper(
                                  'https://github.com/RyanYuuki/AnymeX/issues');
                            },
                            leading: const Icon(Icons.bug_report),
                            title: context.l10n.featuresIssues,
                            subtitle:
                                context.l10n.ifYouHaveAnIssueOr,
                          ),
                          CustomListTile(
                            onTap: () {
                              navigate(() => const _ForksPage());
                            },
                            leading: const Icon(Icons.call_split_rounded),
                            title: context.l10n.forks,
                            subtitle: context.l10n.communityForksOfAnymex,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainer.opaque(0.5),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: CustomSection(
                        icon: Iconsax.info_circle,
                        title: context.l10n.others,
                        subtitle: context.l10n.otherStuffs,
                        items: [
                          CustomListTile(
                            onTap: () async {
                              await showPolicySheet(context, PolicyType.tos);
                            },
                            leading: const Icon(HugeIcons.strokeRoundedPolicy),
                            title: context.l10n.termsOfServicePrivacyPolicy,
                          ),
                          CustomListTile(
                            onTap: () async {
                              await showPolicySheet(
                                  context, PolicyType.commentPolicy);
                            },
                            leading:
                                const Icon(HugeIcons.strokeRoundedAlertSquare),
                            title: context.l10n.commentPolicy,
                          ),
                          // CustomListTile(
                          //   onTap: () async {
                          //     await showPolicySheet(
                          //         context, PolicyType.watchTogetherPolicy);
                          //   },
                          //   leading: const Icon(Icons.people_rounded),
                          //   title: context.l10n.watchTogetherPolicy,
                          // ),
                          CustomListTile(
                            onTap: () async {
                              snackBar(context.l10n.checkingForUpdates);
                              Get.find<Settings>()
                                  .checkForUpdates(context, manualCheck: true);
                            },
                            leading: const Icon(Icons.system_update),
                            title: context.l10n.checkForUpdates,
                            subtitle:
                                'Download & install updates in-app with automatic restart',
                          ),
                          CustomListTile(
                            onTap: () {
                              navigate(() => const VersionHistoryPage());
                            },
                            leading: const Icon(Icons.history_rounded),
                            title: 'Version History',
                            subtitle:
                                'Browse releases, commits, changelogs, and roll back versions',
                          ),
                          Obx(() {
                            final settings = Get.find<Settings>();
                            final channel = settings.updateChannel.value;
                            return CustomListTile(
                              onTap: () => _pickUpdateChannel(context, settings),
                              leading: const Icon(Icons.tune_rounded),
                              title: 'Update Channel',
                              subtitle: '${channel.label} — ${channel.description}',
                            );
                          }),
                          Obx(() {
                            final settings = Get.find<Settings>();
                            final repo = settings.effectiveUpdateRepo;
                            return CustomListTile(
                              onTap: () => _pickUpdateRepo(context, settings),
                              leading: const Icon(Icons.source_rounded),
                              title: 'Update Repository & Branch',
                              subtitle: '${repo.slug} (${repo.branch})',
                            );
                          }),
                          if (DesktopSourceUpdater.canBuildLocally() &&
                              AppBuildInfo.resolveWorkspaceDir() != null)
                            CustomListTile(
                              onTap: () {
                                final ws = AppBuildInfo.resolveWorkspaceDir();
                                if (ws == null) return;
                                UpdateManager().showSourceBuildDialog(
                                  context,
                                  localWorkspaceDir: Directory(ws),
                                );
                              },
                              leading: const Icon(Icons.build_circle_outlined),
                              title: 'Rebuild & Install from Local Source',
                              subtitle: AppBuildInfo.resolveWorkspaceDir() ?? '',
                            ),
                          CustomListTile(
                            leading: const Icon(Iconsax.toggle_on),
                            title: context.l10n.enableBetaUpdates,
                            subtitle: context.l10n.checkUpdatesFromBetaChannel,
                            trailing: Obx(
                              () => Switch(
                                value: Get.find<Settings>()
                                    .enableBetaUpdates
                                    .value,
                                onChanged: (value) {
                                  Get.find<Settings>()
                                      .saveBetaUpdateToggle(value);
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                )
      ),
    );
  }

  Future<void> _pickUpdateChannel(
    BuildContext context,
    Settings settings,
  ) async {
    final selected = await showModalBottomSheet<AppUpdateChannel>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Update Channel',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            for (final ch in AppUpdateChannel.values)
              RadioListTile<AppUpdateChannel>(
                value: ch,
                groupValue: settings.updateChannel.value,
                title: Text(ch.label),
                subtitle: Text(ch.description),
                onChanged: (v) => Navigator.of(ctx).pop(v),
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (selected != null) {
      settings.saveUpdateChannel(selected);
    }
  }

  Future<void> _pickUpdateRepo(
    BuildContext context,
    Settings settings,
  ) async {
    final current = settings.effectiveUpdateRepo;
    final repoController = TextEditingController(text: current.slug);
    final branchController = TextEditingController(text: current.branch);
    final presets = UpdateRepoPreset.effectivePresets();
    final chosen = await showModalBottomSheet<GitHubRepoSpec>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Update Repository & Branch',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            for (final preset in presets)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  preset.isOfficial
                      ? Icons.verified_rounded
                      : Icons.call_split_rounded,
                ),
                title: Text(preset.label),
                subtitle: Text('${preset.slug} (${preset.defaultBranch})'),
                trailing: current.slug.toLowerCase() ==
                        preset.slug.toLowerCase()
                    ? const Icon(Icons.check_circle_rounded)
                    : null,
                onTap: () => Navigator.of(ctx).pop(
                  GitHubRepoSpec.tryParse(
                    preset.slug,
                    branch: preset.defaultBranch,
                  ),
                ),
              ),
            const Divider(height: 20),
            TextField(
              controller: repoController,
              decoration: const InputDecoration(
                labelText: 'Repository (owner/repo or URL)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: branchController,
              decoration: const InputDecoration(
                labelText: 'Branch',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {
                  final spec = GitHubRepoSpec.tryParse(
                    repoController.text,
                    branch: branchController.text,
                  );
                  if (spec == null) {
                    errorSnackBar('Invalid repository or branch');
                    return;
                  }
                  Navigator.of(ctx).pop(spec);
                },
                child: const Text('Save Custom Repository'),
              ),
            ),
          ],
        ),
      ),
    );
    repoController.dispose();
    branchController.dispose();
    if (chosen != null) {
      settings.saveUpdateRepository(chosen.slug, branch: chosen.branch);
    }
  }
}

class _ForksPage extends StatelessWidget {
  const _ForksPage();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.colors;
    return AnymeXScaffold(
      body: Column(
        children: [
          NestedHeader(title: context.l10n.forks),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _forks.length,
              itemBuilder: (context, index) {
                final fork = _forks[index];
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainer.opaque(0.5),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: colors.outlineVariant.withOpacity(0.35),
                      width: 1,
                    ),
                  ),
                  child: ListTile(
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    onTap: () async => launchUrlHelper(fork.repoUrl),
                    leading: CircleAvatar(
                      backgroundImage:
                          CachedNetworkImageProvider(fork.devAvatarUrl),
                      backgroundColor: colors.primaryContainer,
                    ),
                    title: AnymeXText(
                      fork.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AnymeXText(
                          fork.description,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurface.withOpacity(0.6),
                          ),
                        ),
                        AnymeXText(
                          'by ${fork.devName}',
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.primary,
                          ),
                        ),
                      ],
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(HugeIcons.strokeRoundedGithub),
                          onPressed: () async => launchUrlHelper(fork.repoUrl),
                        ),
                        if (fork.discordUrl != null)
                          IconButton(
                            icon: const Icon(HugeIcons.strokeRoundedDiscord),
                            onPressed: () async =>
                                launchUrlHelper(fork.discordUrl!),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
