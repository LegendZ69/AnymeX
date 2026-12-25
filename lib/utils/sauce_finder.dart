import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anymex/models/sauce/sauce_result.dart';
import 'package:anymex/utils/logger.dart';
import 'package:http/http.dart' as http;

class SauceFinder {
  static Future<SauceResult?> findSauce(File imageFile) async {
    try {
      final bytes = await imageFile.readAsBytes();
      final results = await searchTraceMoe(
        imageBytes: bytes,
        filename: imageFile.uri.pathSegments.isNotEmpty
            ? imageFile.uri.pathSegments.last
            : 'image.jpg',
        limit: 1,
      );
      return results.isNotEmpty ? results.first : null;
    } catch (e) {
      Logger.e('Error in findSauce', error: e);
      return null;
    }
  }

  /// Searches trace.moe using either raw image bytes (multipart upload) or a
  /// public image URL, returning deduplicated top matches with full AniList info.
  static Future<List<SauceResult>> searchTraceMoe({
    Uint8List? imageBytes,
    String? imageUrl,
    String filename = 'search.jpg',
    int limit = 8,
    http.Client? client,
  }) async {
    if ((imageBytes == null || imageBytes.isEmpty) &&
        (imageUrl == null || imageUrl.trim().isEmpty)) {
      throw ArgumentError('Provide either imageBytes or imageUrl.');
    }

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      http.Response response;
      if (imageBytes != null && imageBytes.isNotEmpty) {
        final uri =
            Uri.parse('https://api.trace.moe/search?cutBorders=true&anilistInfo');
        final request = http.MultipartRequest('POST', uri);
        request.files.add(
          http.MultipartFile.fromBytes('image', imageBytes, filename: filename),
        );
        final streamed = await httpClient
            .send(request)
            .timeout(const Duration(seconds: 25));
        response = await http.Response.fromStream(streamed);
      } else {
        final uri = Uri.parse(
          'https://api.trace.moe/search?cutBorders=true&anilistInfo&url=${Uri.encodeComponent(imageUrl!.trim())}',
        );
        response = await httpClient.get(uri).timeout(const Duration(seconds: 25));
      }

      if (response.statusCode != 200) {
        throw HttpException(
          'trace.moe request failed (HTTP ${response.statusCode})',
        );
      }

      final jsonData = json.decode(response.body) as Map<String, dynamic>;
      final errorText = (jsonData['error'] ?? '').toString().trim();
      if (errorText.isNotEmpty) {
        throw Exception(errorText);
      }

      final rawResults = jsonData['result'];
      if (rawResults is! List || rawResults.isEmpty) {
        return const [];
      }

      return parseTraceMoeResults(rawResults, limit: limit);
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }

  /// Parses raw trace.moe result entries, deduplicating by AniList ID while
  /// preserving the highest-similarity frame for each anime.
  static List<SauceResult> parseTraceMoeResults(
    List<dynamic> rawResults, {
    int limit = 8,
  }) {
    final parsed = <SauceResult>[];
    final bestByKey = <String, SauceResult>{};

    for (final entry in rawResults) {
      if (entry is! Map) continue;
      final result = SauceResult.fromJson(Map<String, dynamic>.from(entry));
      final dedupKey = result.anilistId.isNotEmpty
          ? 'al:${result.anilistId}'
          : 'fn:${result.name.toLowerCase()}';
      final existing = bestByKey[dedupKey];
      if (existing == null || result.similarity > existing.similarity) {
        bestByKey[dedupKey] = result;
      }
    }

    parsed.addAll(bestByKey.values);
    parsed.sort((a, b) => b.similarity.compareTo(a.similarity));
    if (parsed.length > limit) {
      return parsed.sublist(0, limit);
    }
    return parsed;
  }
}
