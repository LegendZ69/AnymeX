import 'package:anymex/services/koharu/koharu_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('KoharuMetadataReader.parseConfigToml', () {
    const reader = KoharuMetadataReader();

    test(
      'ignores stale legacy [pipeline.ocr]/[pipeline.detection] tables in modern config.toml and resolves Koharu defaults',
      () {
        const mixedConfig = '''
[agent]

[pipeline.detection]
model = "koharu-layout-rfdetr-seg-2xl"

[pipeline.inpainting]
model = "lama"

[pipeline.ocr]
model = "paddleocr-vl-1.6"

[pipeline.translation]
target_language = "en-US"

[pipeline.translation.model]
model = "kimi-k3"
provider = "openai-compatible"

[pipeline.translator]
instructions = ""
model = "vertexai/gemini-4-neon"
safety_filter = "off"
target = "en"
vision = true

[pipeline.translator.batching]
mode = "auto"

[typesetting]
font_families = [
    "CCWildWords",
    "Adobe 黑体 Std",
]

[providers.vertexai]
project = "demo-project"
''';
        final parsed = reader.parseConfigToml(mixedConfig);
        expect(parsed.translationProvider, 'vertexai');
        expect(parsed.translationModel, 'gemini-4-neon');
        expect(parsed.targetLanguage, 'en');
        expect(parsed.detectionModel, 'koharu-layout-highres');
        expect(parsed.ocrModel, 'hayai-ocr');
        expect(parsed.inpaintingModel, 'lama');
        expect(
          parsed.detectionDisplayLabel,
          'Koharu Layout HighRes (koharu-layout-highres)',
        );
        expect(parsed.ocrDisplayLabel, 'Hayai OCR (hayai-ocr)');
        expect(parsed.inpaintingDisplayLabel, 'LaMa (lama)');
        expect(parsed.fontFamilies, [
          'CCWildWords',
          'Adobe 黑体 Std',
          '微軟正黑體',
          '小塚ゴシック Pr6N',
        ]);
        expect(parsed.batching, 'auto');
      },
    );

    test('honors explicit modern [pipeline.recognizer] and [pipeline.inpainter]', () {
      const customModern = '''
[pipeline.recognizer]
model = "manga-ocr-ar"

[pipeline.inpainter]
model = "flux3-klein"

[pipeline.translator]
model = "openai/gpt-5"
target = "ja"
''';
      final custom = reader.parseConfigToml(customModern);
      expect(custom.ocrModel, 'manga-ocr-ar');
      expect(custom.ocrDisplayLabel, 'Manga OCR AR (manga-ocr-ar)');
      expect(custom.inpaintingModel, 'flux3-klein');
      expect(custom.inpaintingDisplayLabel, 'FLUX.3 Klein (flux3-klein)');
      expect(custom.detectionModel, 'koharu-layout-highres');
    });

    test('still parses pure legacy config.toml when no modern sections exist', () {
      const pureLegacy = '''
[pipeline.detection]
model = "legacy-det"

[pipeline.ocr]
model = "paddleocr-vl-1.6"

[pipeline.inpainting]
model = "lama"

[pipeline.translation]
target_language = "en-US"

[pipeline.translation.model]
provider = "openai"
model = "gpt-4o"
''';
      final legacy = reader.parseConfigToml(pureLegacy);
      expect(legacy.detectionModel, 'legacy-det');
      expect(legacy.ocrModel, 'paddleocr-vl-1.6');
      expect(legacy.translationProvider, 'openai');
      expect(legacy.translationModel, 'gpt-4o');
      expect(legacy.targetLanguage, 'en-US');
    });
  });
}
