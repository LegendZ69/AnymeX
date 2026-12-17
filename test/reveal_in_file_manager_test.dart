import 'dart:io';

import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('revealCommandForOs', () {
    test('uses /usr/bin/open -R on macOS preserving spaces, brackets, and CJK', () {
      const path = '/Users/me/Manga/[Test] テスト (Vol. 1)/Ch 01.cbz';
      final cmd = revealCommandForOs(path, os: 'macos');
      expect(cmd.executable, equals('/usr/bin/open'));
      expect(cmd.arguments, equals(['-R', path]));
    });

    test('uses explorer.exe /select, on Windows', () {
      const path = r'C:\Users\me\Manga\Series (01)\Ch 01.cbz';
      final cmd = revealCommandForOs(path, os: 'windows');
      expect(cmd.executable, equals('explorer.exe'));
      expect(cmd.arguments.first, equals('/select,'));
      expect(cmd.arguments[1], contains('Ch 01.cbz'));
    });

    test('uses xdg-open on Linux with existing directory or parent directory', () {
      final tempDir = Directory.systemTemp.createTempSync('anymex_reveal_test_');
      try {
        final file = File('${tempDir.path}/chapter 1.cbz')..writeAsBytesSync([1, 2, 3]);
        final dirCmd = revealCommandForOs(tempDir.path, os: 'linux');
        expect(dirCmd.executable, equals('xdg-open'));
        expect(dirCmd.arguments, equals([tempDir.path]));

        final fileCmd = revealCommandForOs(file.path, os: 'linux');
        expect(fileCmd.executable, equals('xdg-open'));
        expect(fileCmd.arguments, equals([tempDir.path]));
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });
  });

  group('resolveChapterLocalPathSync', () {
    test('resolves existing chapter.localPath directly', () {
      final tempDir = Directory.systemTemp.createTempSync('anymex_ch_path_');
      try {
        final ch = Chapter(
          title: 'Chapter 1',
          number: 1,
          localPath: tempDir.path,
        );
        expect(resolveChapterLocalPathSync(chapter: ch), equals(tempDir.path));
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('resolves existing local chapter.link when localPath is null', () {
      final tempDir = Directory.systemTemp.createTempSync('anymex_ch_link_');
      try {
        final archive = File('${tempDir.path}/ch01.cbz')..writeAsBytesSync([0]);
        final ch = Chapter(
          title: 'Chapter 1',
          number: 1,
          link: archive.path,
          sourceName: 'local',
        );
        expect(resolveChapterLocalPathSync(chapter: ch), equals(archive.path));
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('returns null when neither localPath nor link exists on disk', () {
      final ch = Chapter(
        title: 'Chapter 999',
        number: 999,
        link: 'https://mangadex.org/chapter/abc',
        localPath: '/nonexistent/path/anymex/ch999',
      );
      expect(resolveChapterLocalPathSync(chapter: ch), isNull);
    });
  });
}
