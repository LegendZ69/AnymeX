import 'dart:convert';
import 'dart:io';

import 'package:anymex/utils/app_build_info.dart';
import 'package:http/http.dart' as http;

/// How the app checks for updates.
enum AppUpdateChannel {
  releases,
  preReleases,
  latestCommit;

  String get label => switch (this) {
        AppUpdateChannel.releases => 'Stable Releases',
        AppUpdateChannel.preReleases => 'Pre-Releases / Beta',
        AppUpdateChannel.latestCommit => 'Latest Commit',
      };

  String get description => switch (this) {
        AppUpdateChannel.releases =>
          'Notify only on stable published GitHub releases',
        AppUpdateChannel.preReleases =>
          'Include beta, nightly, and pre-release builds',
        AppUpdateChannel.latestCommit =>
          'Track the latest commit on the selected branch',
      };

  static AppUpdateChannel fromIndex(int? index) {
    if (index == null ||
        index < 0 ||
        index >= AppUpdateChannel.values.length) {
      return AppUpdateChannel.releases;
    }
    return AppUpdateChannel.values[index];
  }
}

/// Built-in GitHub repository presets offered in About / Version History.
class UpdateRepoPreset {
  const UpdateRepoPreset({
    required this.slug,
    required this.defaultBranch,
    required this.label,
    this.isOfficial = false,
  });

  final String slug;
  final String defaultBranch;
  final String label;
  final bool isOfficial;

  static const official = UpdateRepoPreset(
    slug: 'RyanYuuki/AnymeX',
    defaultBranch: 'main',
    label: 'Official AnymeX',
    isOfficial: true,
  );

  static const preview = UpdateRepoPreset(
    slug: 'Shebyyy/AnymeX-Preview',
    defaultBranch: 'main',
    label: 'AnymeX Preview (Beta)',
  );

  static const fork = UpdateRepoPreset(
    slug: 'LegendZ69/AnymeX',
    defaultBranch: 'better-anymex',
    label: 'Better AnymeX Fork',
  );

  static const defaultRepo = official;

  static const presets = [official, preview, fork];

  static List<UpdateRepoPreset> effectivePresets({String? buildRepoOverride}) {
    final buildSpec = GitHubRepoSpec.tryParse(
      buildRepoOverride ?? AppBuildInfo.resolveBuildRepo() ?? '',
    );
    if (buildSpec == null) return presets;
    final alreadyListed = presets.any(
      (p) => p.slug.toLowerCase() == buildSpec.slug.toLowerCase(),
    );
    if (alreadyListed) return presets;
    return [
      UpdateRepoPreset(
        slug: buildSpec.slug,
        defaultBranch: buildSpec.branch,
        label: 'Build Repo (${buildSpec.slug})',
      ),
      ...presets,
    ];
  }
}

/// Validated `owner/repo` + `branch` specification for GitHub API queries.
class GitHubRepoSpec {
  const GitHubRepoSpec({
    required this.owner,
    required this.repo,
    this.branch = 'main',
  });

  final String owner;
  final String repo;
  final String branch;

  String get slug => '$owner/$repo';

  String get htmlUrl => 'https://github.com/$owner/$repo';

  String branchUrl([String? customBranch]) =>
      '$htmlUrl/tree/${Uri.encodeComponent(customBranch ?? branch)}';

  Uri sourceArchiveUri(String ref, {bool zip = false}) => Uri.https(
        'codeload.github.com',
        '/$owner/$repo/${zip ? 'zip' : 'tar.gz'}/${Uri.encodeComponent(ref)}',
      );

  static final RegExp _segmentPattern = RegExp(r'^[A-Za-z0-9_.-]+$');
  static final RegExp _branchPattern = RegExp(r'^[A-Za-z0-9_./-]+$');

  static GitHubRepoSpec? tryParse(String raw, {String? branch}) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.host.toLowerCase() != 'github.com') return null;
      final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segments.length < 2) return null;
      trimmed = '${segments[0]}/${segments[1]}';
    }

    if (trimmed.endsWith('.git')) {
      trimmed = trimmed.substring(0, trimmed.length - 4);
    }
    trimmed = trimmed.replaceAll(RegExp(r'^/+|/+$'), '');

    final parts = trimmed.split('/');
    if (parts.length != 2) return null;
    final owner = parts[0].trim();
    final repo = parts[1].trim();
    if (!_segmentPattern.hasMatch(owner) || !_segmentPattern.hasMatch(repo)) {
      return null;
    }

    final cleanBranch = (branch ?? 'main').trim();
    final effectiveBranch =
        cleanBranch.isNotEmpty && isValidBranch(cleanBranch)
            ? cleanBranch
            : 'main';

    return GitHubRepoSpec(owner: owner, repo: repo, branch: effectiveBranch);
  }

  static GitHubRepoSpec defaultSpec({
    String? branch,
    String? buildRepoOverride,
  }) {
    final fromDefine = tryParse(
      buildRepoOverride ?? AppBuildInfo.resolveBuildRepo() ?? '',
      branch: branch,
    );
    if (fromDefine != null) return fromDefine;
    final cleanBranch =
        (branch ?? UpdateRepoPreset.defaultRepo.defaultBranch).trim();
    final effectiveBranch =
        cleanBranch.isNotEmpty && isValidBranch(cleanBranch)
            ? cleanBranch
            : UpdateRepoPreset.defaultRepo.defaultBranch;
    return tryParse(
      UpdateRepoPreset.defaultRepo.slug,
      branch: effectiveBranch,
    )!;
  }

  static GitHubRepoSpec resolve(
    String? rawSlug, {
    String? branch,
    String? buildRepoOverride,
  }) {
    return tryParse(rawSlug ?? '', branch: branch) ??
        defaultSpec(branch: branch, buildRepoOverride: buildRepoOverride);
  }

  static bool isValidBranch(String rawBranch) {
    final trimmed = rawBranch.trim();
    return trimmed.isNotEmpty &&
        !trimmed.contains('..') &&
        _branchPattern.hasMatch(trimmed);
  }

  @override
  bool operator ==(Object other) =>
      other is GitHubRepoSpec &&
      other.owner.toLowerCase() == owner.toLowerCase() &&
      other.repo.toLowerCase() == repo.toLowerCase() &&
      other.branch == branch;

  @override
  int get hashCode =>
      Object.hash(owner.toLowerCase(), repo.toLowerCase(), branch);
}

class GitHubApiException extends HttpException {
  GitHubApiException(
    super.message, {
    required this.statusCode,
    super.uri,
    this.isRateLimited = false,
    this.rateLimitResetAt,
    this.apiMessage,
  });

  final int statusCode;
  final bool isRateLimited;
  final DateTime? rateLimitResetAt;
  final String? apiMessage;

  bool get isNotFound => statusCode == 404 || statusCode == 422;

  bool get isBranchOrCommitNotFound =>
      statusCode == 422 ||
      (statusCode == 404 &&
          (apiMessage?.toLowerCase().contains('no commit found') ?? false));
}

class UpdateAsset {
  final String url;
  final int size;
  final String name;

  const UpdateAsset(this.url, {this.size = 0, this.name = ''});

  String get fileName {
    if (name.isNotEmpty) return name;
    final uri = Uri.tryParse(url);
    final last = uri?.pathSegments.lastOrNull;
    if (last != null && last.isNotEmpty) return last;
    return url.split('/').lastOrNull ?? '';
  }

  @override
  bool operator ==(Object other) =>
      other is UpdateAsset &&
      other.url == url &&
      other.size == size &&
      other.name == name;

  @override
  int get hashCode => Object.hash(url, size, name);
}

class CommitFileChange {
  const CommitFileChange({
    required this.filename,
    required this.status,
    required this.additions,
    required this.deletions,
    this.patch,
  });

  final String filename;
  final String status;
  final int additions;
  final int deletions;
  final String? patch;
}

class CommitInfo {
  const CommitInfo({
    required this.sha,
    required this.message,
    required this.authorName,
    this.authorLogin,
    this.date,
    required this.url,
    this.files = const [],
    this.additions = 0,
    this.deletions = 0,
  });

  final String sha;
  final String message;
  final String authorName;
  final String? authorLogin;
  final DateTime? date;
  final String url;
  final List<CommitFileChange> files;
  final int additions;
  final int deletions;

  String get shortSha => AppBuildInfo.shortSha(sha);

  String get _normalizedMessage => message.replaceAll(r'\n', '\n');

  String get title => _normalizedMessage.split('\n').first.trim();

  String get body {
    final normalized = _normalizedMessage;
    final newline = normalized.indexOf('\n');
    return newline < 0 ? '' : normalized.substring(newline + 1).trim();
  }
}

class CommitComparison {
  const CommitComparison({
    required this.baseSha,
    required this.headSha,
    required this.aheadBy,
    this.behindBy = 0,
    required this.status,
    required this.compareUrl,
    this.commits = const [],
    this.workflowRunUrl,
  });

  final String baseSha;
  final String headSha;
  final int aheadBy;
  final int behindBy;
  final String status;
  final String compareUrl;
  final List<CommitInfo> commits;
  final String? workflowRunUrl;

  bool get hasNewerCommits =>
      aheadBy > 0 || (status == 'diverged' && commits.isNotEmpty);
}

class UpdateInfo {
  final String version;
  final String notes;
  final String pageUrl;
  final List<UpdateAsset> assets;
  final DateTime? publishedAt;
  final bool prerelease;
  final String? tagName;
  final String? commitSha;
  final String? currentCommitSha;
  final String? repository;
  final String? branch;
  final int? commitsAhead;
  final List<CommitInfo> commits;
  final String? compareUrl;
  final String? workflowRunUrl;
  final bool isCommitUpdate;
  final UpdateInfo? latestRelease;

  const UpdateInfo({
    required this.version,
    required this.notes,
    required this.pageUrl,
    this.assets = const [],
    this.publishedAt,
    this.prerelease = false,
    this.tagName,
    this.commitSha,
    this.currentCommitSha,
    this.repository,
    this.branch,
    this.commitsAhead,
    this.commits = const [],
    this.compareUrl,
    this.workflowRunUrl,
    this.isCommitUpdate = false,
    this.latestRelease,
  });

  bool get isPreRelease => prerelease || version.contains('-');

  UpdateInfo copyWith({
    String? version,
    String? notes,
    String? pageUrl,
    List<UpdateAsset>? assets,
    DateTime? publishedAt,
    bool? prerelease,
    String? tagName,
    String? commitSha,
    String? currentCommitSha,
    String? repository,
    String? branch,
    int? commitsAhead,
    List<CommitInfo>? commits,
    String? compareUrl,
    String? workflowRunUrl,
    bool? isCommitUpdate,
    UpdateInfo? latestRelease,
  }) {
    return UpdateInfo(
      version: version ?? this.version,
      notes: notes ?? this.notes,
      pageUrl: pageUrl ?? this.pageUrl,
      assets: assets ?? this.assets,
      publishedAt: publishedAt ?? this.publishedAt,
      prerelease: prerelease ?? this.prerelease,
      tagName: tagName ?? this.tagName,
      commitSha: commitSha ?? this.commitSha,
      currentCommitSha: currentCommitSha ?? this.currentCommitSha,
      repository: repository ?? this.repository,
      branch: branch ?? this.branch,
      commitsAhead: commitsAhead ?? this.commitsAhead,
      commits: commits ?? this.commits,
      compareUrl: compareUrl ?? this.compareUrl,
      workflowRunUrl: workflowRunUrl ?? this.workflowRunUrl,
      isCommitUpdate: isCommitUpdate ?? this.isCommitUpdate,
      latestRelease: latestRelease ?? this.latestRelease,
    );
  }
}

class _CachedResponse {
  const _CachedResponse({required this.etag, required this.body});
  final String etag;
  final String body;
}

/// Client for GitHub Releases, Commits, Comparisons, and Workflow Runs with
/// ETag caching and optional local GitHub token discovery to avoid rate limits.
class GitHubUpdateService {
  const GitHubUpdateService._();

  static final Map<String, _CachedResponse> _etagCache = {};
  static String? _cachedToken;
  static DateTime? _tokenCheckedAt;

  static Future<String?> _resolveGitHubToken() async {
    final now = DateTime.now();
    if (_tokenCheckedAt != null &&
        now.difference(_tokenCheckedAt!) < const Duration(minutes: 5)) {
      return _cachedToken;
    }
    _tokenCheckedAt = now;

    final envToken = (Platform.environment['GITHUB_TOKEN'] ??
            Platform.environment['GH_TOKEN'] ??
            '')
        .trim();
    if (envToken.isNotEmpty) {
      _cachedToken = envToken;
      return _cachedToken;
    }

    if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
      try {
        final proc = await Process.start('git', ['credential', 'fill']);
        proc.stdin.writeln('protocol=https');
        proc.stdin.writeln('host=github.com');
        proc.stdin.writeln('');
        await proc.stdin.close();
        final out = await proc.stdout
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 2));
        final code = await proc.exitCode.timeout(const Duration(seconds: 2));
        if (code == 0) {
          for (final line in out.split('\n')) {
            if (line.startsWith('password=')) {
              final token = line.substring('password='.length).trim();
              if (token.isNotEmpty) {
                _cachedToken = token;
                return _cachedToken;
              }
            }
          }
        }
      } catch (_) {}
    }

    _cachedToken = null;
    return null;
  }

  static Future<http.Response> _get(
    Uri uri, {
    http.Client? client,
  }) async {
    final owned = client == null ? http.Client() : null;
    final effective = client ?? owned!;
    try {
      final token = await _resolveGitHubToken();
      final cached = _etagCache[uri.toString()];
      final headers = <String, String>{
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'BetterAnymeX',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        if (cached != null) 'If-None-Match': cached.etag,
      };
      var res = await effective
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 401 && token != null) {
        _cachedToken = null;
        headers.remove('Authorization');
        res = await effective
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 20));
      }
      if (res.statusCode == 304 && cached != null) {
        return http.Response(cached.body, 200, headers: res.headers);
      }
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final etag = res.headers['etag'];
        if (etag != null && etag.isNotEmpty) {
          _etagCache[uri.toString()] = _CachedResponse(
            etag: etag,
            body: res.body,
          );
        }
      } else if ((res.statusCode == 403 || res.statusCode == 429) &&
          cached != null) {
        return http.Response(cached.body, 200, headers: res.headers);
      }
      return res;
    } finally {
      owned?.close();
    }
  }

  static void _ensureSuccess(http.Response res, Uri uri) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    String? apiMessage;
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map<String, dynamic>) {
        apiMessage = decoded['message'] as String?;
      }
    } catch (_) {}
    final remaining = int.tryParse(res.headers['x-ratelimit-remaining'] ?? '');
    final resetEpoch = int.tryParse(res.headers['x-ratelimit-reset'] ?? '');
    final rateLimited = res.statusCode == 429 ||
        (res.statusCode == 403 &&
            (remaining == 0 ||
                (apiMessage?.toLowerCase().contains('rate limit') ?? false)));
    throw GitHubApiException(
      'GitHub API request failed (${res.statusCode})'
      '${apiMessage != null ? ': $apiMessage' : ''}',
      statusCode: res.statusCode,
      uri: uri,
      isRateLimited: rateLimited,
      rateLimitResetAt: resetEpoch != null
          ? DateTime.fromMillisecondsSinceEpoch(resetEpoch * 1000).toLocal()
          : null,
      apiMessage: apiMessage,
    );
  }

  static final RegExp _bodyCommitPattern = RegExp(
    r'(?:<!--\s*commit\s*:\s*|(?:^|\n)\s*commit\s*:\s*)([0-9a-fA-F]{7,40})\b',
    caseSensitive: false,
  );

  static String? _extractCommitShaFromReleaseBody(String body) {
    final match = _bodyCommitPattern.firstMatch(body);
    if (match == null) return null;
    return AppBuildInfo.normalizeSha(match.group(1));
  }

  static UpdateInfo? parseRelease(
    Map<String, dynamic> release, {
    String? repository,
  }) {
    if (release['draft'] as bool? ?? false) return null;
    final tagName =
        (release['tag_name'] as String?) ?? (release['name'] as String?) ?? '';
    final cleanVersion = tagName
        .trim()
        .replaceFirst(RegExp(r'^[vV]'), '')
        .split('+')
        .first;
    if (cleanVersion.isEmpty) return null;

    final body = (release['body'] as String?) ?? '';
    final htmlUrl = (release['html_url'] as String?) ?? '';
    final prerelease = release['prerelease'] as bool? ?? false;
    final targetCommitish = release['target_commitish'] as String?;
    final commitSha = AppBuildInfo.normalizeSha(targetCommitish) ??
        _extractCommitShaFromReleaseBody(body);
    final rawAssets = release['assets'] as List<dynamic>? ?? const [];
    final assets = <UpdateAsset>[
      for (final asset in rawAssets.whereType<Map<String, dynamic>>())
        if (asset['browser_download_url'] case final Object url)
          UpdateAsset(
            '$url',
            size: (asset['size'] as num?)?.toInt() ?? 0,
            name: (asset['name'] as String?) ?? '',
          ),
    ];

    return UpdateInfo(
      version: cleanVersion,
      notes: body,
      pageUrl: htmlUrl,
      assets: assets,
      publishedAt: DateTime.tryParse(
        (release['published_at'] as String?) ?? '',
      )?.toLocal(),
      prerelease: prerelease,
      tagName: tagName.trim(),
      commitSha: commitSha,
      repository: repository,
    );
  }

  static CommitInfo? parseCommit(Map<String, dynamic> json) {
    final sha = (json['sha'] as String?)?.trim() ?? '';
    if (sha.isEmpty) return null;
    final commit = json['commit'] as Map<String, dynamic>? ?? const {};
    final authorMeta = commit['author'] as Map<String, dynamic>? ?? const {};
    final githubAuthor = json['author'] as Map<String, dynamic>?;
    final message = (commit['message'] as String?) ?? '';
    final authorName = (authorMeta['name'] as String?) ??
        (githubAuthor?['login'] as String?) ??
        'Unknown';
    final dateStr = authorMeta['date'] as String?;
    final stats = json['stats'] as Map<String, dynamic>?;
    final rawFiles = json['files'] as List<dynamic>? ?? const [];
    final files = <CommitFileChange>[
      for (final f in rawFiles.whereType<Map<String, dynamic>>())
        CommitFileChange(
          filename: (f['filename'] as String?) ?? '',
          status: (f['status'] as String?) ?? 'modified',
          additions: (f['additions'] as num?)?.toInt() ?? 0,
          deletions: (f['deletions'] as num?)?.toInt() ?? 0,
          patch: f['patch'] as String?,
        ),
    ];

    return CommitInfo(
      sha: sha,
      message: message,
      authorName: authorName,
      authorLogin: githubAuthor?['login'] as String?,
      date: dateStr != null ? DateTime.tryParse(dateStr)?.toLocal() : null,
      url: (json['html_url'] as String?) ?? '',
      files: files,
      additions: (stats?['additions'] as num?)?.toInt() ?? 0,
      deletions: (stats?['deletions'] as num?)?.toInt() ?? 0,
    );
  }

  static Future<UpdateInfo?> fetchLatestRelease(
    GitHubRepoSpec repo, {
    bool includePreReleases = false,
    http.Client? client,
  }) async {
    if (!includePreReleases) {
      final uri = Uri.https(
        'api.github.com',
        '/repos/${repo.owner}/${repo.repo}/releases/latest',
      );
      final res = await _get(uri, client: client);
      if (res.statusCode == 404) return null;
      _ensureSuccess(res, uri);
      final release = jsonDecode(res.body) as Map<String, dynamic>;
      return parseRelease(release, repository: repo.slug);
    }

    final releases = await fetchReleases(repo, perPage: 10, client: client);
    return releases.firstOrNull;
  }

  static Future<List<UpdateInfo>> fetchReleases(
    GitHubRepoSpec repo, {
    int perPage = 25,
    int page = 1,
    http.Client? client,
  }) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/${repo.owner}/${repo.repo}/releases',
      {'per_page': '$perPage', 'page': '$page'},
    );
    final res = await _get(uri, client: client);
    _ensureSuccess(res, uri);
    final raw = jsonDecode(res.body) as List<dynamic>;
    final list = <UpdateInfo>[];
    for (final item in raw.whereType<Map<String, dynamic>>()) {
      final parsed = parseRelease(item, repository: repo.slug);
      if (parsed != null) list.add(parsed);
    }
    return list;
  }

  static Future<CommitInfo> fetchLatestCommit(
    GitHubRepoSpec repo, {
    http.Client? client,
  }) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/${repo.owner}/${repo.repo}/commits/${repo.branch}',
    );
    final res = await _get(uri, client: client);
    _ensureSuccess(res, uri);
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    final parsed = parseCommit(json);
    if (parsed == null) {
      throw GitHubApiException(
        'Malformed commit payload from GitHub',
        statusCode: res.statusCode,
        uri: uri,
      );
    }
    return parsed;
  }

  static Future<CommitInfo?> fetchCommitDetail(
    GitHubRepoSpec repo,
    String sha, {
    http.Client? client,
  }) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/${repo.owner}/${repo.repo}/commits/$sha',
    );
    final res = await _get(uri, client: client);
    if (res.statusCode == 404 || res.statusCode == 422) return null;
    _ensureSuccess(res, uri);
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return parseCommit(json);
  }

  static Future<List<CommitInfo>> fetchCommits(
    GitHubRepoSpec repo, {
    int perPage = 30,
    int page = 1,
    http.Client? client,
  }) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/${repo.owner}/${repo.repo}/commits',
      {'sha': repo.branch, 'per_page': '$perPage', 'page': '$page'},
    );
    final res = await _get(uri, client: client);
    _ensureSuccess(res, uri);
    final raw = jsonDecode(res.body) as List<dynamic>;
    final list = <CommitInfo>[];
    for (final item in raw.whereType<Map<String, dynamic>>()) {
      final parsed = parseCommit(item);
      if (parsed != null) list.add(parsed);
    }
    return list;
  }

  static Future<String?> fetchTagCommitSha(
    GitHubRepoSpec repo,
    String version, {
    http.Client? client,
  }) async {
    final clean = version.trim().replaceFirst(RegExp(r'^[vV]'), '');
    if (clean.isEmpty) return null;
    for (final candidate in ['v$clean', clean]) {
      final uri = Uri.https(
        'api.github.com',
        '/repos/${repo.owner}/${repo.repo}/commits/$candidate',
      );
      final res = await _get(uri, client: client);
      if (res.statusCode == 404 || res.statusCode == 422) continue;
      _ensureSuccess(res, uri);
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final sha = AppBuildInfo.normalizeSha(json['sha'] as String?);
      if (sha != null) return sha;
    }
    return null;
  }

  static Future<CommitComparison> compareCommits(
    GitHubRepoSpec repo, {
    required String base,
    required String head,
    http.Client? client,
  }) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/${repo.owner}/${repo.repo}/compare/$base...$head',
    );
    final res = await _get(uri, client: client);
    if (res.statusCode == 404 || res.statusCode == 422) {
      final commits = await fetchCommits(repo, perPage: 20, client: client);
      final headCommit = commits.firstOrNull;
      return CommitComparison(
        baseSha: base,
        headSha: headCommit?.sha ?? head,
        aheadBy: commits.length,
        status: 'diverged',
        compareUrl: repo.branchUrl(),
        commits: commits,
      );
    }
    _ensureSuccess(res, uri);
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    final rawCommits = json['commits'] as List<dynamic>? ?? const [];
    final commits = <CommitInfo>[];
    for (final item in rawCommits.whereType<Map<String, dynamic>>()) {
      final parsed = parseCommit(item);
      if (parsed != null) commits.add(parsed);
    }
    final reversed = commits.reversed.toList();
    final baseCommit = json['base_commit'] as Map<String, dynamic>?;
    final headCommit = reversed.firstOrNull;
    return CommitComparison(
      baseSha: (baseCommit?['sha'] as String?) ?? base,
      headSha: headCommit?.sha ?? head,
      aheadBy: (json['ahead_by'] as num?)?.toInt() ?? reversed.length,
      behindBy: (json['behind_by'] as num?)?.toInt() ?? 0,
      status: (json['status'] as String?) ?? 'ahead',
      compareUrl: (json['html_url'] as String?) ?? repo.branchUrl(),
      commits: reversed,
    );
  }

  static Future<String?> fetchLatestWorkflowRunUrl(
    GitHubRepoSpec repo, {
    required String headSha,
    http.Client? client,
  }) async {
    try {
      final uri = Uri.https(
        'api.github.com',
        '/repos/${repo.owner}/${repo.repo}/actions/runs',
        {'head_sha': headSha, 'per_page': '5'},
      );
      final res = await _get(uri, client: client);
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final runs = (json['workflow_runs'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      if (runs.isEmpty) return null;
      final preferred = runs.firstWhere(
        (r) => r['conclusion'] == 'success',
        orElse: () => runs.first,
      );
      final htmlUrl = preferred['html_url'] as String?;
      return (htmlUrl != null && htmlUrl.isNotEmpty) ? htmlUrl : null;
    } catch (_) {
      return null;
    }
  }

  static String describeError(Object error) {
    if (error is GitHubApiException) {
      if (error.isRateLimited) {
        final reset = error.rateLimitResetAt;
        if (reset != null) {
          final hh = reset.hour.toString().padLeft(2, '0');
          final mm = reset.minute.toString().padLeft(2, '0');
          return 'GitHub API rate limit reached. Try again after $hh:$mm.';
        }
        return 'GitHub API rate limit reached. Try again later.';
      }
      if (error.isBranchOrCommitNotFound) {
        return 'Branch or commit not found on this repository.';
      }
      if (error.statusCode == 404) {
        return 'Repository or release not found (HTTP 404).';
      }
      return error.apiMessage ?? error.message;
    }
    return error.toString();
  }
}
