import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class ImageDimensions {
  final int width;
  final int height;
  const ImageDimensions(this.width, this.height);
}

/// Fast pure-Dart image header & magic-byte inspection utilities used by both
/// the manga reader and the download pipeline.
class ImageHeaderInspector {
  const ImageHeaderInspector._();

  static bool isKnownImageMagic(List<int> bytes) {
    if (bytes.length < 4) return false;
    final b0 = bytes[0] & 0xFF;
    final b1 = bytes[1] & 0xFF;
    final b2 = bytes[2] & 0xFF;
    final b3 = bytes[3] & 0xFF;
    // JPEG
    if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) return true;
    // PNG
    if (bytes.length >= 8 &&
        b0 == 0x89 &&
        b1 == 0x50 &&
        b2 == 0x4E &&
        b3 == 0x47 &&
        (bytes[4] & 0xFF) == 0x0D &&
        (bytes[5] & 0xFF) == 0x0A &&
        (bytes[6] & 0xFF) == 0x1A &&
        (bytes[7] & 0xFF) == 0x0A) {
      return true;
    }
    // WEBP (RIFF....WEBP)
    if (bytes.length >= 12 &&
        b0 == 0x52 &&
        b1 == 0x49 &&
        b2 == 0x46 &&
        b3 == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // GIF
    if (bytes.length >= 6 &&
        b0 == 0x47 &&
        b1 == 0x49 &&
        b2 == 0x46 &&
        b3 == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return true;
    }
    // BMP
    if (b0 == 0x42 && b1 == 0x4D) return true;
    // AVIF / HEIF / HEIC (ISOBMFF ftyp)
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = ascii.decode(bytes.sublist(8, 12), allowInvalid: true).toLowerCase();
      if (brand == 'avif' ||
          brand == 'avis' ||
          brand == 'heic' ||
          brand == 'heix' ||
          brand == 'hevc' ||
          brand == 'hevx' ||
          brand == 'mif1' ||
          brand == 'msf1') {
        return true;
      }
    }
    // JPEG XL
    if (b0 == 0xFF && b1 == 0x0A) return true;
    if (bytes.length >= 12 &&
        b0 == 0x00 &&
        b1 == 0x00 &&
        b2 == 0x00 &&
        b3 == 0x0C &&
        bytes[4] == 0x4A &&
        bytes[5] == 0x58 &&
        bytes[6] == 0x4C &&
        bytes[7] == 0x20) {
      return true;
    }
    return false;
  }

  static bool looksLikeNonImagePayload(
    List<int> bytes, {
    String? contentType,
  }) {
    if (bytes.isEmpty) return true;
    if (isKnownImageMagic(bytes)) return false;

    final ct = (contentType ?? '').toLowerCase();
    if (ct.startsWith('text/html') || ct.startsWith('application/xhtml')) {
      return true;
    }

    final scanLen = bytes.length < 512 ? bytes.length : 512;
    var offset = 0;
    if (scanLen >= 3 &&
        (bytes[0] & 0xFF) == 0xEF &&
        (bytes[1] & 0xFF) == 0xBB &&
        (bytes[2] & 0xFF) == 0xBF) {
      offset = 3;
    }
    while (offset < scanLen) {
      final c = bytes[offset] & 0xFF;
      if (c == 0x20 || c == 0x09 || c == 0x0D || c == 0x0A) {
        offset++;
      } else {
        break;
      }
    }
    if (offset >= scanLen) return true;

    final head =
        utf8.decode(bytes.sublist(offset, scanLen), allowMalformed: true).toLowerCase();
    if (head.startsWith('<!doctype') ||
        head.startsWith('<html') ||
        head.startsWith('<head') ||
        head.startsWith('<body') ||
        head.startsWith('<script') ||
        head.startsWith('<title') ||
        head.startsWith('<error')) {
      return true;
    }
    if (head.startsWith('<?xml') && !head.contains('<svg')) {
      return true;
    }
    if (head.startsWith('{') &&
        (ct.contains('json') ||
            head.contains('"error"') ||
            head.contains('"message"'))) {
      return true;
    }
    return false;
  }

  static Future<bool> isValidImageFile(
    File file, {
    bool requireKnownMagic = false,
  }) async {
    try {
      if (!await file.exists()) return false;
      final len = await file.length();
      if (len <= 0) return false;
      final raf = await file.open();
      try {
        final head = await raf.read(len < 512 ? len : 512);
        if (requireKnownMagic) {
          return isKnownImageMagic(head);
        }
        return !looksLikeNonImagePayload(head);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return false;
    }
  }

  static String? detectExtensionFromBytes(List<int> bytes) {
    if (bytes.length < 4) return null;
    final b0 = bytes[0] & 0xFF;
    final b1 = bytes[1] & 0xFF;
    final b2 = bytes[2] & 0xFF;
    final b3 = bytes[3] & 0xFF;
    if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) return '.jpg';
    if (bytes.length >= 8 &&
        b0 == 0x89 &&
        b1 == 0x50 &&
        b2 == 0x4E &&
        b3 == 0x47) {
      return '.png';
    }
    if (bytes.length >= 12 &&
        b0 == 0x52 &&
        b1 == 0x49 &&
        b2 == 0x46 &&
        b3 == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return '.webp';
    }
    if (bytes.length >= 6 &&
        b0 == 0x47 &&
        b1 == 0x49 &&
        b2 == 0x46 &&
        b3 == 0x38) {
      return '.gif';
    }
    if (b0 == 0x42 && b1 == 0x4D) return '.bmp';
    return null;
  }

  /// Reads image pixel dimensions directly from file headers without decoding pixels.
  static Future<ImageDimensions?> readDimensionsFromFile(File file) async {
    try {
      if (!await file.exists()) return null;
      final len = await file.length();
      if (len < 12) return null;
      final raf = await file.open();
      try {
        // 64 KiB covers almost all JPEG EXIF/ICC headers + SOF markers, PNG, WEBP, GIF, BMP.
        final readLen = len < 65536 ? len : 65536;
        final bytes = await raf.read(readLen);
        final dims = readDimensionsFromBytes(bytes);
        if (dims != null) return dims;
        // Rare JPEGs with very large ICC/EXIF profiles before SOF: scan up to 512 KiB.
        if (len > readLen && bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
          await raf.setPosition(0);
          final moreLen = len < 524288 ? len : 524288;
          final moreBytes = await raf.read(moreLen);
          return readDimensionsFromBytes(moreBytes);
        }
        return null;
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
  }

  static ImageDimensions? readDimensionsFromBytes(Uint8List bytes) {
    if (bytes.length < 12) return null;
    final b0 = bytes[0];
    final b1 = bytes[1];
    final b2 = bytes[2];
    final b3 = bytes[3];

    // PNG: width at 16..19, height at 20..23 (big-endian)
    if (bytes.length >= 24 && b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47) {
      final bd = ByteData.sublistView(bytes);
      final w = bd.getUint32(16, Endian.big);
      final h = bd.getUint32(20, Endian.big);
      if (w > 0 && h > 0) return ImageDimensions(w, h);
    }

    // GIF: width at 6..7, height at 8..9 (little-endian)
    if (bytes.length >= 10 && b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38) {
      final bd = ByteData.sublistView(bytes);
      final w = bd.getUint16(6, Endian.little);
      final h = bd.getUint16(8, Endian.little);
      if (w > 0 && h > 0) return ImageDimensions(w, h);
    }

    // BMP: width at 18..21, height at 22..25 (little-endian signed)
    if (bytes.length >= 26 && b0 == 0x42 && b1 == 0x4D) {
      final bd = ByteData.sublistView(bytes);
      final w = bd.getInt32(18, Endian.little).abs();
      final h = bd.getInt32(22, Endian.little).abs();
      if (w > 0 && h > 0) return ImageDimensions(w, h);
    }

    // WEBP
    if (bytes.length >= 30 &&
        b0 == 0x52 &&
        b1 == 0x49 &&
        b2 == 0x46 &&
        b3 == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      final chunk = ascii.decode(bytes.sublist(12, 16), allowInvalid: true);
      if (chunk == 'VP8X' && bytes.length >= 30) {
        final w = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
        final h = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
        if (w > 0 && h > 0) return ImageDimensions(w, h);
      } else if (chunk == 'VP8 ' && bytes.length >= 30) {
        final bd = ByteData.sublistView(bytes);
        final w = bd.getUint16(26, Endian.little) & 0x3FFF;
        final h = bd.getUint16(28, Endian.little) & 0x3FFF;
        if (w > 0 && h > 0) return ImageDimensions(w, h);
      } else if (chunk == 'VP8L' && bytes.length >= 25) {
        final bits = bytes[21] |
            (bytes[22] << 8) |
            (bytes[23] << 16) |
            (bytes[24] << 24);
        final w = (bits & 0x3FFF) + 1;
        final h = ((bits >> 14) & 0x3FFF) + 1;
        if (w > 0 && h > 0) return ImageDimensions(w, h);
      }
    }

    // JPEG: walk markers until SOF0..SOF3, SOF5..SOF7, SOF9..SOF11, SOF13..SOF15
    if (b0 == 0xFF && b1 == 0xD8) {
      var offset = 2;
      while (offset + 4 < bytes.length) {
        while (offset < bytes.length && bytes[offset] != 0xFF) {
          offset++;
        }
        while (offset < bytes.length && bytes[offset] == 0xFF) {
          offset++;
        }
        if (offset >= bytes.length) break;
        final marker = bytes[offset++];
        if (marker == 0xD9 || marker == 0xDA) break; // EOI or SOS
        if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
          continue;
        }
        if (offset + 2 > bytes.length) break;
        final segLen = (bytes[offset] << 8) | bytes[offset + 1];
        if (segLen < 2) break;
        final isSof = (marker >= 0xC0 && marker <= 0xC3) ||
            (marker >= 0xC5 && marker <= 0xC7) ||
            (marker >= 0xC9 && marker <= 0xCB) ||
            (marker >= 0xCD && marker <= 0xCF);
        if (isSof) {
          if (offset + 7 <= bytes.length) {
            final h = (bytes[offset + 3] << 8) | bytes[offset + 4];
            final w = (bytes[offset + 5] << 8) | bytes[offset + 6];
            if (w > 0 && h > 0) return ImageDimensions(w, h);
          }
          break;
        }
        offset += segLen;
      }
    }

    return null;
  }
}
