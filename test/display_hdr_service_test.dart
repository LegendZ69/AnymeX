import 'package:anymex/utils/display_hdr_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('classifyVideoHdrFormat', () {
    test('detects Dolby Vision from codec, mpv flag, or title metadata', () {
      expect(
        classifyVideoHdrFormat(dolbyVisionHint: true),
        VideoHdrFormat.dolbyVision,
      );
      expect(
        classifyVideoHdrFormat(codec: 'dvhe.08.06', gamma: 'pq'),
        VideoHdrFormat.dolbyVision,
      );
      expect(
        classifyVideoHdrFormat(
          metadataHint: 'Movie.2026.2160p.WEB-DL.Dolby.Vision.mkv',
        ),
        VideoHdrFormat.dolbyVision,
      );
      expect(
        classifyVideoHdrFormat(
          metadataHint: 'Anime.S01E01.2160p.DV.HDR.mkv',
        ),
        VideoHdrFormat.dolbyVision,
      );
    });

    test('does not misclassify DVDRip as Dolby Vision', () {
      expect(
        classifyVideoHdrFormat(
          primaries: 'bt.709',
          gamma: 'bt.1886',
          metadataHint: 'Classic.Anime.480p.DVDRip.x264.mkv',
        ),
        VideoHdrFormat.sdr,
      );
    });

    test('detects HDR10+, HLG, HDR10/PQ, and SDR accurately', () {
      expect(
        classifyVideoHdrFormat(
          gamma: 'pq',
          primaries: 'bt.2020',
          metadataHint: 'Film.2160p.HDR10+.HEVC.mkv',
        ),
        VideoHdrFormat.hdr10Plus,
      );
      expect(
        classifyVideoHdrFormat(gamma: 'hlg', primaries: 'bt.2020'),
        VideoHdrFormat.hlg,
      );
      expect(
        classifyVideoHdrFormat(gamma: 'arib-std-b67'),
        VideoHdrFormat.hlg,
      );
      expect(
        classifyVideoHdrFormat(gamma: 'pq', primaries: 'bt.2020'),
        VideoHdrFormat.hdr10,
      );
      expect(
        classifyVideoHdrFormat(sigPeak: 4.9),
        VideoHdrFormat.hdr10,
      );
      expect(
        classifyVideoHdrFormat(maxLuma: 1000),
        VideoHdrFormat.hdr10,
      );
      expect(
        classifyVideoHdrFormat(
          primaries: 'bt.709',
          gamma: 'bt.1886',
          sigPeak: 1.0,
          maxLuma: 100,
        ),
        VideoHdrFormat.sdr,
      );
    });
  });

  group('DisplayHdrCapabilities', () {
    test('formats summary labels for HDR/DV, HDR, P3 SDR, and plain SDR', () {
      final dv = DisplayHdrCapabilities.fromMap(const {
        'hdrSupported': true,
        'dolbyVisionSupported': true,
        'wideGamutSupported': true,
        'currentEdrHeadroom': 2.0,
        'maxPotentialEdrHeadroom': 8.0,
      });
      expect(dv.hdrSupported, isTrue);
      expect(dv.dolbyVisionSupported, isTrue);
      expect(dv.summaryLabel, 'HDR · Dolby Vision · 8.0× EDR');

      final hdrOnly = DisplayHdrCapabilities.fromMap(const {
        'hdrSupported': true,
        'dolbyVisionSupported': false,
        'wideGamutSupported': true,
        'currentEdrHeadroom': 2.0,
        'maxPotentialEdrHeadroom': 4.0,
      });
      expect(hdrOnly.summaryLabel, 'HDR Display · 4.0× EDR');

      final p3Sdr = DisplayHdrCapabilities.fromMap(const {
        'hdrSupported': false,
        'dolbyVisionSupported': false,
        'wideGamutSupported': true,
        'currentEdrHeadroom': 1.0,
        'maxPotentialEdrHeadroom': 1.0,
      });
      expect(p3Sdr.summaryLabel, 'SDR Display (Display P3)');

      final sdr = DisplayHdrCapabilities.fromMap(const {
        'hdrSupported': false,
        'dolbyVisionSupported': false,
        'wideGamutSupported': false,
        'currentEdrHeadroom': 1.0,
        'maxPotentialEdrHeadroom': 1.0,
      });
      expect(sdr.summaryLabel, 'SDR Display');
    });
  });
}
