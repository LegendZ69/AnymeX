import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SourcePreference.fromAniyomiDesktopJson', () {
    test('parses camelCase checkBox type emitted by Desktop sidecar (Suwayomi)', () {
      final pref = SourcePreference.fromAniyomiDesktopJson({
        'key': 'suwayomi_basic_auth',
        'title': 'Use Basic Auth',
        'summary': 'Enable HTTP Basic authentication',
        'type': 'checkBox',
        'value': true,
      });

      expect(pref.type, 'checkBox');
      expect(pref.checkBoxPreference, isNotNull);
      expect(pref.checkBoxPreference!.title, 'Use Basic Auth');
      expect(pref.checkBoxPreference!.summary, 'Enable HTTP Basic authentication');
      expect(pref.checkBoxPreference!.value, isTrue);
    });

    test('parses lowercase checkbox type emitted by Android bridge', () {
      final pref = SourcePreference.fromJson({
        'key': 'flag',
        'title': 'Enable Flag',
        'summary': 'Summary text',
        'type': 'checkbox',
        'value': 'false',
      });

      expect(pref.checkBoxPreference, isNotNull);
      expect(pref.checkBoxPreference!.value, isFalse);
    });

    test('preserves dialogTitle and dialogMessage on EditTextPreference', () {
      final pref = SourcePreference.fromAniyomiDesktopJson({
        'key': 'host_url',
        'title': 'Server URL',
        'summary': 'http://localhost:4567',
        'type': 'text',
        'value': 'http://localhost:4567',
        'dialogTitle': 'Suwayomi Server URL',
        'dialogMessage': 'Enter the base URL of your Suwayomi server.',
      });

      expect(pref.editTextPreference, isNotNull);
      expect(pref.editTextPreference!.dialogTitle, 'Suwayomi Server URL');
      expect(
        pref.editTextPreference!.dialogMessage,
        'Enter the base URL of your Suwayomi server.',
      );
      expect(pref.editTextPreference!.value, 'http://localhost:4567');
    });

    test('parses list, multi_select, switch, and category without throwing', () {
      final listPref = SourcePreference.fromAniyomiDesktopJson({
        'key': 'sort_mode',
        'title': 'Sort Mode',
        'type': 'list',
        'value': 'latest',
        'entries': ['Popular', 'Latest'],
        'entryValues': ['popular', 'latest'],
      });
      expect(listPref.listPreference, isNotNull);
      expect(listPref.listPreference!.valueIndex, 1);

      final multiPref = SourcePreference.fromAniyomiDesktopJson({
        'key': 'cats',
        'title': 'Categories',
        'type': 'multi_select',
        'value': ['1', '3'],
        'entries': ['A', 'B', 'C'],
        'entryValues': ['1', '2', '3'],
      });
      expect(multiPref.multiSelectListPreference, isNotNull);
      expect(multiPref.multiSelectListPreference!.values, ['1', '3']);

      final categoryPref = SourcePreference.fromAniyomiDesktopJson({
        'key': null,
        'title': 'Connection',
        'type': 'category',
        'value': null,
      });
      expect(categoryPref.type, 'category');
      expect(categoryPref.title, 'Connection');
    });
  });
}
