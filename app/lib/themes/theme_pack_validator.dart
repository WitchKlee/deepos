// Strict validation for theme pack archives (theme.json + optional PNGs/fonts).

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'theme_pack.dart';

const themeArchiveByteCap = 48 * 1024 * 1024;
const _themeArchiveEntryCap = 256;
const themeJsonCap = 128 * 1024;
const themeImageByteCap = 8 * 1024 * 1024;
const themeFontByteCap = 16 * 1024 * 1024;
const themeTotalAssetByteCap = 32 * 1024 * 1024;
const themeImageSideCap = 4096;
const themeImageDecodedCap = 16 * 1024 * 1024;

class ThemeValidationException implements Exception {
  const ThemeValidationException(this.code, [this.detail]);

  final String code;
  final String? detail;

  @override
  String toString() => 'ThemeValidationException($code${detail == null ? '' : ': $detail'})';
}

void _need(bool condition, String code, [String? detail]) {
  if (!condition) throw ThemeValidationException(code, detail);
}

/// Canonical filename key for detecting case-insensitive collisions across platforms.
String themeAssetAlias(String name) => name.trim().toLowerCase();

/// Strict UTF-8 JSON decoding (rejects invalid UTF-8 sequences).
Object? decodeThemeJson(Uint8List bytes) {
  final String text;
  try {
    text = utf8.decode(bytes, allowMalformed: false);
  } on FormatException {
    throw const ThemeValidationException('json-utf8');
  }
  try {
    return jsonDecode(text);
  } on FormatException {
    throw const ThemeValidationException('json-syntax');
  }
}

/// Validated ZIP archive reader for local theme packs.
class ThemeArchive {
  ThemeArchive._(this._files);

  final Map<String, Uint8List> _files;

  Set<String> get fileNames => _files.keys.toSet();

  static ThemeArchive read(Uint8List bytes) {
    _need(bytes.length <= themeArchiveByteCap, 'archive-size');
    final Archive decoded;
    try {
      decoded = ZipDecoder().decodeBytes(bytes);
    } on Object {
      throw const ThemeValidationException('archive-corrupt');
    }
    _need(decoded.length <= _themeArchiveEntryCap, 'archive-entries');
    final files = <String, Uint8List>{};
    final aliases = <String>{};
    var expanded = 0;
    for (final entry in decoded) {
      final rawName = entry.name;
      if (rawName.startsWith('__MACOSX/') || rawName == '__MACOSX') continue;
      final normalized = _cleanArchivePath(rawName, isFile: entry.isFile);
      if (normalized == null) continue;
      if (!entry.isFile) continue;
      _need(aliases.add(themeAssetAlias(normalized)), 'archive-path', normalized);
      _need(entry.size >= 0 && entry.size <= themeArchiveByteCap, 'archive-member-size', normalized);
      expanded += entry.size;
      _need(expanded <= themeArchiveByteCap, 'archive-expanded-size');
      final content = entry.readBytes();
      _need(content != null, 'archive-corrupt', normalized);
      final data = content!;
      _need(data.length <= themeArchiveByteCap, 'archive-member-size', normalized);
      files[normalized] = data;
    }
    return ThemeArchive._(files);
  }

  static String? _cleanArchivePath(String raw, {required bool isFile}) {
    _need(!raw.contains('\\') && !raw.contains('\x00'), 'archive-path', raw);
    if (!isFile && raw.endsWith('/')) {
      final trimmed = raw.substring(0, raw.length - 1);
      if (trimmed.isEmpty) return null;
      raw = trimmed;
    }
    _need(raw.isNotEmpty && !raw.startsWith('/') && !raw.endsWith('/'), 'archive-path', raw);
    final segments = raw.split('/');
    for (final seg in segments) {
      _need(seg.isNotEmpty && seg != '.' && seg != '..', 'archive-path', raw);
      for (final unit in seg.codeUnits) {
        _need(unit >= 0x20 && unit != 0x7F, 'archive-path', raw);
      }
    }
    return raw;
  }

  /// Paths in the archive matching [fileName] at root or one directory deep.
  List<String> manifestPaths(String fileName) {
    final matches = <String>[];
    for (final path in _files.keys) {
      if (path == fileName) {
        matches.add(path);
        continue;
      }
      final slash = path.indexOf('/');
      if (slash > 0 && path.indexOf('/', slash + 1) == -1 && path.substring(slash + 1) == fileName) {
        matches.add(path);
      }
    }
    return matches;
  }

  Uint8List readFile(String path, {required int maxBytes}) {
    final data = _files[path];
    _need(data != null, 'archive-member-missing', path);
    _need(data!.length <= maxBytes, 'archive-member-size', path);
    return data;
  }
}

bool isValidThemeFontBytes(Uint8List bytes) {
  if (bytes.length < 12 || bytes.length > themeFontByteCap) return false;
  if (bytes[0] == 0x00 && bytes[1] == 0x01 && bytes[2] == 0x00 && bytes[3] == 0x00) {
    return true;
  }
  final tag = String.fromCharCodes(bytes.sublist(0, 4));
  return tag == 'OTTO' || tag == 'true';
}

bool _hasMagic(Uint8List bytes, String magic, [int offset = 0]) {
  if (bytes.length < offset + magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[offset + i] != magic.codeUnitAt(i)) return false;
  }
  return true;
}

int _be32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) | (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3];

/// Width and height from a PNG IHDR chunk; null if header is invalid.
(int, int)? pngSize(Uint8List bytes) {
  if (bytes.length < 24 || !_hasMagic(bytes, '\x89PNG\r\n\x1a\n')) return null;
  if (_be32(bytes, 8) != 13 || !_hasMagic(bytes, 'IHDR', 12)) return null;
  final w = _be32(bytes, 16);
  final h = _be32(bytes, 20);
  if (w <= 0 || h <= 0) return null;
  return (w, h);
}

/// Verifies PNG chunk framing, CRC32 checksums, IHDR/IDAT/IEND presence, and no trailing bytes.
bool pngIntact(Uint8List bytes) {
  if (bytes.length < 33 || !_hasMagic(bytes, '\x89PNG\r\n\x1a\n')) return false;
  var offset = 8;
  var sawIhdr = false;
  var sawIdat = false;
  var sawIend = false;
  while (offset + 12 <= bytes.length) {
    final length = _be32(bytes, offset);
    if (length < 0 || offset + 12 + length > bytes.length) return false;
    final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
    final expectedCrc = _be32(bytes, offset + 8 + length);
    final actualCrc = getCrc32(Uint8List.sublistView(bytes, offset + 4, offset + 8 + length));
    if ((actualCrc & 0xffffffff) != (expectedCrc & 0xffffffff)) return false;
    if (!sawIhdr) {
      if (type != 'IHDR' || length != 13) return false;
      sawIhdr = true;
    } else if (type == 'IDAT') {
      sawIdat = true;
    } else if (type == 'IEND') {
      if (length != 0) return false;
      sawIend = true;
      offset += 12 + length;
      break;
    }
    offset += 12 + length;
  }
  return sawIhdr && sawIdat && sawIend && offset == bytes.length;
}

bool _withinImageCaps(int w, int h) =>
    w >= 1 && h >= 1 && w <= themeImageSideCap && h <= themeImageSideCap && w * h * 4 <= themeImageDecodedCap;

/// The canvas a WebP or GIF decodes to (width, height), read from its header and, for a GIF,
/// its first frame; null when that is cut short, a GIF has no frame, or a WebP is not one of
/// the three layouts.
(int, int)? themeImageCanvas(Uint8List bytes) {
  int le16(int at) => bytes[at] | (bytes[at + 1] << 8);
  int le24(int at) => le16(at) | (bytes[at + 2] << 16);
  if (_hasMagic(bytes, 'GIF8')) {
    // The decoder grows the logical screen to hold a first frame that reaches past it.
    if (bytes.length < 13) return null;
    var at = 13 + (bytes[10] & 0x80 == 0 ? 0 : 3 << ((bytes[10] & 7) + 1));
    while (at + 9 < bytes.length) {
      if (bytes[at] == 0x2C) {
        final right = le16(at + 1) + le16(at + 5), bottom = le16(at + 3) + le16(at + 7);
        return (right > le16(6) ? right : le16(6), bottom > le16(8) ? bottom : le16(8));
      }
      if (bytes[at] != 0x21) return null;
      // An extension: its label, then sub-blocks up to an empty one.
      at += 2;
      while (at < bytes.length && bytes[at] != 0) {
        at += bytes[at] + 1;
      }
      at++;
    }
    return null;
  }
  if (!_hasMagic(bytes, 'RIFF') || !_hasMagic(bytes, 'WEBP', 8) || bytes.length < 30) return null;
  if (_hasMagic(bytes, 'VP8X', 12)) return (le24(24) + 1, le24(27) + 1);
  if (_hasMagic(bytes, 'VP8 ', 12)) return (le16(26) & 0x3FFF, le16(28) & 0x3FFF);
  if (_hasMagic(bytes, 'VP8L', 12)) {
    final bits = le16(21) | (le16(23) << 16);
    return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
  }
  return null;
}

/// Whether [bytes] open with the signature of the format that [name]'s
/// extension claims, so a renamed file cannot pass as another image type.
bool themeImageHeaderMatches(String name, Uint8List bytes) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return _hasMagic(bytes, '\x89PNG\r\n\x1a\n');
  if (lower.endsWith('.webp')) return _hasMagic(bytes, 'RIFF') && _hasMagic(bytes, 'WEBP', 8);
  if (lower.endsWith('.gif')) return _hasMagic(bytes, 'GIF87a') || _hasMagic(bytes, 'GIF89a');
  return false;
}

class ValidatedThemePack {
  const ValidatedThemePack({required this.json, required this.pack, required this.assets});

  final Map<String, Object?> json;
  final ThemePack pack;
  final Map<String, Uint8List> assets;
}

class ThemePackValidator {
  ThemePackValidator._();

  static ValidatedThemePack validateArchive(Uint8List bytes) {
    final archive = ThemeArchive.read(bytes);
    return validateThemeArchive(archive);
  }

  static ValidatedThemePack validateThemeArchive(ThemeArchive archive) {
    final candidates = archive.manifestPaths('theme.json');
    _need(candidates.length == 1, 'archive-theme-count');
    final manifestPath = candidates.single;
    final prefix = manifestPath.substring(0, manifestPath.length - 'theme.json'.length);

    final decoded = decodeThemeJson(archive.readFile(manifestPath, maxBytes: themeJsonCap));
    _need(decoded is Map<String, Object?>, 'theme-json-object');
    final raw = decoded as Map<String, Object?>;

    final ThemePack pack;
    try {
      pack = ThemePack.parse(raw);
    } on FormatException catch (error) {
      throw ThemeValidationException('theme-schema', error.message);
    }

    final referenced = <String>{...pack.referencedImages, ...pack.referencedFonts};
    final aliases = <String>{};
    for (final asset in referenced) {
      final alias = themeAssetAlias(asset);
      _need(aliases.add(alias), 'theme-asset-alias', asset);
    }

    final assets = <String, Uint8List>{};
    var total = 0;
    for (final name in referenced) {
      final fullPath = '$prefix$name';
      _need(archive.fileNames.contains(fullPath), 'theme-asset-missing', name);
      final isImage = pack.referencedImages.contains(name);
      final cap = isImage ? themeImageByteCap : themeFontByteCap;
      final remaining = themeTotalAssetByteCap - total;
      final Uint8List data;
      try {
        data = archive.readFile(fullPath, maxBytes: cap < remaining ? cap : remaining);
      } on ThemeValidationException catch (error) {
        throw ThemeValidationException(
          error.code == 'archive-member-size' ? 'theme-asset-too-large' : error.code,
          name,
        );
      }
      total += data.length;
      assets[name] = data;
    }

    return validateParts(raw, assets);
  }

  static ValidatedThemePack validateParts(
    Map<String, Object?> raw,
    Map<String, Uint8List> assets,
  ) {
    final ThemePack pack;
    try {
      pack = ThemePack.parse(raw);
    } on FormatException catch (error) {
      throw ThemeValidationException('theme-schema', error.message);
    }

    final referencedImages = pack.referencedImages;
    final referencedFonts = pack.referencedFonts;
    final allReferenced = <String>{...referencedImages, ...referencedFonts};
    final aliases = <String>{};
    for (final name in allReferenced) {
      _need(aliases.add(themeAssetAlias(name)), 'theme-asset-alias', name);
    }

    final kept = <String, Uint8List>{};
    var total = 0;
    for (final name in referencedImages) {
      final bytes = assets[name];
      _need(bytes != null, 'theme-asset-missing', name);
      _need(bytes!.isNotEmpty && bytes.length <= themeImageByteCap, 'theme-asset-too-large', name);
      total += bytes.length;
      _need(total <= themeTotalAssetByteCap, 'theme-asset-total-size');
      // WebP and GIF are left to the engine's decoder; only PNG is read in full. Their canvas is
      // still held to the PNG limits: a small file can declare one that takes hundreds of MB to decode.
      if (!name.toLowerCase().endsWith('.png')) {
        _need(themeImageHeaderMatches(name, bytes), 'theme-image-header', name);
        final canvas = themeImageCanvas(bytes);
        _need(canvas != null && _withinImageCaps(canvas.$1, canvas.$2), 'theme-image-dimensions', name);
        kept[name] = bytes;
        continue;
      }
      final size = pngSize(bytes);
      _need(size != null, 'theme-png-header', name);
      final (w, h) = size!;
      _need(_withinImageCaps(w, h), 'theme-png-dimensions', name);
      _need(pngIntact(bytes), 'theme-png-corrupt', name);
      kept[name] = bytes;
    }

    for (final name in referencedFonts) {
      final bytes = assets[name];
      _need(bytes != null, 'theme-asset-missing', name);
      _need(bytes!.isNotEmpty && bytes.length <= themeFontByteCap, 'theme-asset-too-large', name);
      total += bytes.length;
      _need(total <= themeTotalAssetByteCap, 'theme-asset-total-size');
      _need(isValidThemeFontBytes(bytes), 'theme-font-invalid', name);
      kept[name] = bytes;
    }

    final normalized = pack.toJson();
    _need(utf8.encode(jsonEncode(normalized)).length <= themeJsonCap, 'theme-size');
    return ValidatedThemePack(json: normalized, pack: pack, assets: Map.unmodifiable(kept));
  }
}
