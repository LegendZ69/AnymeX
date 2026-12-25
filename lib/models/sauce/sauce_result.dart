class SauceResult {
  final String anilistId;
  final String? malId;
  final String name;
  final String? englishTitle;
  final String? romajiTitle;
  final String? nativeTitle;
  final List<String> synonyms;
  final bool isAdult;
  final int? episode;
  final double? fromSeconds;
  final double? toSeconds;
  final double similarity;
  final String previewImage;
  final String videoUrl;
  final String originalFilename;

  SauceResult({
    required this.anilistId,
    this.malId,
    required this.name,
    this.englishTitle,
    this.romajiTitle,
    this.nativeTitle,
    this.synonyms = const [],
    this.isAdult = false,
    required this.episode,
    this.fromSeconds,
    this.toSeconds,
    required this.similarity,
    required this.previewImage,
    required this.videoUrl,
    required this.originalFilename,
  });

  String get displayTitle {
    if (englishTitle != null && englishTitle!.trim().isNotEmpty) {
      return englishTitle!.trim();
    }
    if (romajiTitle != null && romajiTitle!.trim().isNotEmpty) {
      return romajiTitle!.trim();
    }
    if (nativeTitle != null && nativeTitle!.trim().isNotEmpty) {
      return nativeTitle!.trim();
    }
    return name;
  }

  String? get formattedTimestamp {
    final secs = fromSeconds;
    if (secs == null || secs.isNaN || secs < 0) return null;
    final total = secs.round();
    final hours = total ~/ 3600;
    final mins = (total % 3600) ~/ 60;
    final rem = total % 60;
    final mm = mins.toString().padLeft(2, '0');
    final ss = rem.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
  }

  factory SauceResult.fromJson(Map<String, dynamic> data) {
    final filename = (data['filename'] ?? 'Unknown').toString();
    final List<RegExp> regexPatterns = [
      RegExp(r'\] (.*?) - '),
      RegExp(r'(?:\[[^\]]*\])\s*\[([^\]]+)\]'),
      RegExp(r'^(.*?)\s*-'),
    ];
    String? extractAnimeName(String raw) {
      for (final regex in regexPatterns) {
        final match = regex.firstMatch(raw);
        if (match != null && match.group(1) != null) {
          return match.group(1)!.trim();
        }
      }
      return null;
    }

    String anilistId = '';
    String? malId;
    String? englishTitle;
    String? romajiTitle;
    String? nativeTitle;
    List<String> synonyms = const [];
    bool isAdult = false;

    final rawAnilist = data['anilist'];
    if (rawAnilist is Map) {
      anilistId = rawAnilist['id']?.toString() ?? '';
      malId = rawAnilist['idMal']?.toString();
      isAdult = rawAnilist['isAdult'] == true;
      final titleObj = rawAnilist['title'];
      if (titleObj is Map) {
        englishTitle = titleObj['english']?.toString();
        romajiTitle = titleObj['romaji']?.toString();
        nativeTitle = titleObj['native']?.toString();
      }
      final rawSyns = rawAnilist['synonyms'];
      if (rawSyns is List) {
        synonyms = rawSyns
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
      }
    } else if (rawAnilist != null) {
      anilistId = rawAnilist.toString();
    }

    final resolvedName = (englishTitle?.trim().isNotEmpty == true)
        ? englishTitle!.trim()
        : (romajiTitle?.trim().isNotEmpty == true)
            ? romajiTitle!.trim()
            : (nativeTitle?.trim().isNotEmpty == true)
                ? nativeTitle!.trim()
                : (extractAnimeName(filename) ?? filename);

    int? parsedEpisode;
    final rawEp = data['episode'];
    if (rawEp is int) {
      parsedEpisode = rawEp;
    } else if (rawEp is num) {
      parsedEpisode = rawEp.toInt();
    } else if (rawEp is String) {
      parsedEpisode = int.tryParse(rawEp);
    }

    return SauceResult(
      anilistId: anilistId,
      malId: malId,
      name: resolvedName,
      englishTitle: englishTitle,
      romajiTitle: romajiTitle,
      nativeTitle: nativeTitle,
      synonyms: synonyms,
      isAdult: isAdult,
      episode: parsedEpisode,
      fromSeconds: (data['from'] as num?)?.toDouble(),
      toSeconds: (data['to'] as num?)?.toDouble(),
      similarity: (data['similarity'] as num?)?.toDouble() ?? 0.0,
      previewImage: (data['image'] ?? '').toString(),
      videoUrl: (data['video'] ?? '').toString(),
      originalFilename: filename,
    );
  }
}
