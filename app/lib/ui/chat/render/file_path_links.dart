// Auto-linkifies local/workspace file paths in assistant Markdown replies so users
// can tap `/root/workspace/app.py:42` or `./index.html` directly to open the in-app
// preview (and jump to `:line`), while skipping fenced code blocks, existing links,
// HTML tags, math blocks, and external URLs.

/// Splits a trailing line reference (`:42`, `:42:10`, `:42-50`, `#L42`, `#L42-L50`)
/// from a file link target. Leaves `http://` / `https://` URLs untouched.
({String path, int? line}) splitPathLine(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return (path: raw, line: null);
  var inner = trimmed;
  final angled = inner.startsWith('<') && inner.endsWith('>') && inner.length > 2;
  if (angled) inner = inner.substring(1, inner.length - 1).trim();
  final lower = inner.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://') || lower.startsWith('mailto:')) {
    return (path: raw, line: null);
  }
  final m = _trailingLineRe.firstMatch(inner);
  if (m == null) return (path: raw, line: null);
  final digits = m.group(1) ?? m.group(2);
  final line = digits == null ? null : int.tryParse(digits);
  if (line == null || line < 1) return (path: raw, line: null);
  final base = inner.substring(0, m.start);
  if (base.isEmpty) return (path: raw, line: null);
  return (path: angled ? '<$base>' : base, line: line);
}

final _trailingLineRe = RegExp(r'(?:#L(\d+)(?:-L?\d+)?|:(\d+)(?::\d+|-\d+)?)$');

/// Known extensionless filenames that are still valid workspace text files.
const _extensionlessNames = {
  'readme',
  'license',
  'licence',
  'changelog',
  'dockerfile',
  'makefile',
  'gemfile',
  'podfile',
  'procfile',
  'rakefile',
  'agents.md',
  '.env',
  '.gitignore',
  '.gitattributes',
  '.editorconfig',
  '.bashrc',
  '.profile',
  '.zshrc',
};

/// Unambiguous absolute root prefixes in DeepOS (Ubuntu rootfs + Android storage + Linux).
const _absolutePrefixes = [
  '/root/',
  '/sdcard/',
  '/storage/',
  '/home/',
  '/tmp/',
  '/data/',
  '/etc/',
  '/var/',
  '/opt/',
  '/usr/',
];

/// Returns true if [raw] looks like a linkable file path (optionally with `:line` / `#Lline`).
/// Directories (ending with `/`), URLs, CLI flags, and MIME types return false.
bool isLinkableFilePath(String raw, {required bool fromBacktick}) {
  if (raw.length < 3 || raw.length > 320) return false;
  if (raw.contains('://') ||
      raw.contains('\n') ||
      raw.contains('\r') ||
      raw.contains(' ') ||
      raw.contains('[') ||
      raw.contains(']') ||
      raw.contains('(') ||
      raw.contains(')') ||
      raw.contains('<') ||
      raw.contains('>')) {
    return false;
  }
  if (raw.startsWith('//')) return false;

  final (:path, :line) = splitPathLine(raw);
  if (path.isEmpty || path.endsWith('/')) return false;

  final isKnownAbs = _absolutePrefixes.any(path.startsWith);
  final isDotRel = path.startsWith('./') || path.startsWith('../');
  final hasSlash = path.contains('/');

  if (!isKnownAbs && !isDotRel) {
    // Bare text without backticks only linkifies known absolute or ./ ../ paths
    // to avoid false positives on prose like `foo/bar.js` or domain names.
    if (!fromBacktick || !hasSlash) return false;
    // Reject paths starting with punctuation/flags like `-a/b.py` or `@scope/pkg.js`.
    final first = path.codeUnitAt(0);
    if (!_isPathLeadChar(first)) return false;
  }

  final slash = path.lastIndexOf('/');
  final name = slash < 0 ? path : path.substring(slash + 1);
  if (name.isEmpty || name == '.' || name == '..') return false;

  // Must have a file extension (e.g. `.py`, `.html`, `.md`) or a known extensionless name.
  if (_extensionlessNames.contains(name.toLowerCase())) return true;
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return false;
  final ext = name.substring(dot + 1);
  if (ext.length > 10 || !_extRe.hasMatch(ext)) return false;
  // Exclude pure numeric endings like `v1.2` or `2026/05.01` unless it's a known abs path with `:line`.
  if (_digitsOnlyRe.hasMatch(ext)) return false;
  return true;
}

bool _isPathLeadChar(int cu) =>
    (cu >= 0x30 && cu <= 0x39) || // 0-9
    (cu >= 0x41 && cu <= 0x5A) || // A-Z
    (cu >= 0x61 && cu <= 0x7A) || // a-z
    cu == 0x5F || // _
    cu > 0x7F; // Unicode (e.g. Chinese folder names)

final _extRe = RegExp(r'^[a-zA-Z0-9]+$');
final _digitsOnlyRe = RegExp(r'^\d+$');

final _fenceOpenRe = RegExp(r'^ {0,3}(`{3,}|~{3,})');

/// Rewrites inline file paths (backtick-wrapped or bare `/root/...`, `/sdcard/...`, `./...`)
/// into Markdown links `[path](path)` outside fenced code blocks, existing links/images,
/// inline HTML tags, and math spans.
///
/// Preserves the exact input [String] identity (`identical`) when nothing changes so
/// `StreamingMarkdownPreparation` keeps its zero-copy fast path.
String linkifyFilePaths(String markdown) {
  if (markdown.isEmpty || (!markdown.contains('/') && !markdown.contains('`'))) {
    return markdown;
  }

  StringBuffer? out;
  var emittedUpTo = 0;
  var pos = 0;
  final len = markdown.length;

  String? fenceMarker;
  var inDisplayMath = false;

  while (pos < len) {
    final nl = markdown.indexOf('\n', pos);
    final lineEnd = nl < 0 ? len : nl;
    final nextPos = nl < 0 ? len : nl + 1;
    final line = markdown.substring(pos, lineEnd);

    if (fenceMarker != null) {
      final trimmed = line.trim();
      if (trimmed.length >= fenceMarker.length &&
          trimmed.startsWith(fenceMarker) &&
          trimmed.split('').every((c) => c == fenceMarker![0])) {
        fenceMarker = null;
      }
      pos = nextPos;
      continue;
    }

    final fence = _fenceOpenRe.firstMatch(line);
    if (fence != null) {
      final marker = fence.group(1)!;
      // Backtick fences cannot contain backticks in the info string.
      if (marker[0] != '`' || !line.substring(fence.end).contains('`')) {
        fenceMarker = marker;
        pos = nextPos;
        continue;
      }
    }

    if (line.trim() == r'$$') {
      inDisplayMath = !inDisplayMath;
      pos = nextPos;
      continue;
    }
    if (inDisplayMath) {
      pos = nextPos;
      continue;
    }

    if (line.contains('/') || line.contains('`')) {
      final rewritten = _linkifyLine(line);
      if (!identical(rewritten, line)) {
        out ??= StringBuffer();
        if (pos > emittedUpTo) out.write(markdown.substring(emittedUpTo, pos));
        out.write(rewritten);
        emittedUpTo = lineEnd;
      }
    }

    pos = nextPos;
  }

  if (out == null) return markdown;
  if (emittedUpTo < len) out.write(markdown.substring(emittedUpTo));
  return out.toString();
}

/// Scans a single non-fenced Markdown line, skipping existing `[...](...)` links,
/// `![...](...)` images, `<...>` HTML/autolinks, `$...$` inline math, and external URLs.
String _linkifyLine(String line) {
  StringBuffer? out;
  var emitted = 0;
  var i = 0;
  final n = line.length;

  while (i < n) {
    final ch = line.codeUnitAt(i);

    // Skip existing Markdown links / images: `[...](...)` or `![...](...)`.
    if (ch == 0x21 /* ! */ && i + 1 < n && line.codeUnitAt(i + 1) == 0x5B /* [ */) {
      final end = _skipMarkdownLink(line, i + 1);
      if (end > 0) {
        i = end;
        continue;
      }
    } else if (ch == 0x5B /* [ */) {
      final end = _skipMarkdownLink(line, i);
      if (end > 0) {
        i = end;
        continue;
      }
    }

    // Skip HTML tags / autolinks `<...>`.
    if (ch == 0x3C /* < */) {
      final close = line.indexOf('>', i + 1);
      if (close > i) {
        i = close + 1;
        continue;
      }
    }

    // Skip inline math `$...$` (not `$$`).
    if (ch == 0x24 /* $ */ && (i == 0 || line.codeUnitAt(i - 1) != 0x5C)) {
      if (i + 1 < n && line.codeUnitAt(i + 1) == 0x24) {
        final close = line.indexOf(r'$$', i + 2);
        if (close > i) {
          i = close + 2;
          continue;
        }
      } else {
        final close = line.indexOf(r'$', i + 1);
        if (close > i + 1) {
          i = close + 1;
          continue;
        }
      }
    }

    // Inline backtick code span: single backtick only (skip ``...``).
    if (ch == 0x60 /* ` */) {
      var ticks = 1;
      while (i + ticks < n && line.codeUnitAt(i + ticks) == 0x60) {
        ticks++;
      }
      final close = _findClosingTicks(line, i + ticks, ticks);
      if (close < 0) {
        i += ticks;
        continue;
      }
      if (ticks == 1) {
        final inner = line.substring(i + 1, close);
        if (isLinkableFilePath(inner, fromBacktick: true)) {
          out ??= StringBuffer();
          if (i > emitted) out.write(line.substring(emitted, i));
          out.write('[$inner]($inner)');
          emitted = close + 1;
        }
      }
      i = close + ticks;
      continue;
    }

    // Skip external URLs (`http://`, `https://`, `mailto:`, `dshgo://`, `file://`).
    if ((ch == 0x68 || ch == 0x6D || ch == 0x64 || ch == 0x66) && _startsWithUrl(line, i)) {
      i = _skipUrlToken(line, i);
      continue;
    }

    // Bare path candidate: must sit on a clean left boundary.
    if ((ch == 0x2F /* / */ || ch == 0x2E /* . */) && (i == 0 || _isLeftBoundary(line.codeUnitAt(i - 1)))) {
      final tokenEnd = _scanBareTokenEnd(line, i);
      if (tokenEnd > i + 2) {
        final trimmedEnd = _trimTrailingPunctuation(line, i, tokenEnd);
        if (trimmedEnd > i + 2) {
          final candidate = line.substring(i, trimmedEnd);
          if (isLinkableFilePath(candidate, fromBacktick: false)) {
            out ??= StringBuffer();
            if (i > emitted) out.write(line.substring(emitted, i));
            out.write('[$candidate]($candidate)');
            emitted = trimmedEnd;
            i = trimmedEnd;
            continue;
          }
        }
      }
    }

    i++;
  }

  if (out == null) return line;
  if (emitted < n) out.write(line.substring(emitted));
  return out.toString();
}

int _findClosingTicks(String s, int from, int ticks) {
  final n = s.length;
  var i = from;
  while (i < n) {
    if (s.codeUnitAt(i) == 0x60) {
      var run = 1;
      while (i + run < n && s.codeUnitAt(i + run) == 0x60) {
        run++;
      }
      if (run == ticks) return i;
      i += run;
    } else {
      i++;
    }
  }
  return -1;
}

/// If `s[openBracket]` starts a `[label](dest)` Markdown link, returns index after `)`;
/// otherwise returns -1.
int _skipMarkdownLink(String s, int openBracket) {
  final n = s.length;
  var depth = 0;
  var i = openBracket;
  while (i < n) {
    final c = s.codeUnitAt(i);
    if (c == 0x5C /* \ */) {
      i += 2;
      continue;
    }
    if (c == 0x5B) {
      depth++;
    } else if (c == 0x5D) {
      depth--;
      if (depth == 0) break;
    }
    i++;
  }
  if (i >= n || i + 1 >= n || s.codeUnitAt(i + 1) != 0x28 /* ( */) return -1;
  var parenDepth = 0;
  var j = i + 1;
  while (j < n) {
    final c = s.codeUnitAt(j);
    if (c == 0x5C) {
      j += 2;
      continue;
    }
    if (c == 0x28) {
      parenDepth++;
    } else if (c == 0x29) {
      parenDepth--;
      if (parenDepth == 0) return j + 1;
    }
    j++;
  }
  return -1;
}

bool _startsWithUrl(String s, int i) =>
    s.startsWith('http://', i) ||
    s.startsWith('https://', i) ||
    s.startsWith('mailto:', i) ||
    s.startsWith('dshgo://', i) ||
    s.startsWith('file://', i);

int _skipUrlToken(String s, int i) {
  final n = s.length;
  while (i < n) {
    final c = s.codeUnitAt(i);
    if (c <= 0x20 || c == 0x29 || c == 0x3E || c == 0x5D || c == 0x22 || c == 0x27) break;
    i++;
  }
  return i;
}

bool _isLeftBoundary(int cu) {
  if (cu <= 0x20) return true; // whitespace
  return switch (cu) {
    0x28 /* ( */ ||
    0x5B /* [ */ ||
    0x7B /* { */ ||
    0x3A /* : */ ||
    0x2C /* , */ ||
    0x3B /* ; */ ||
    0x22 /* " */ ||
    0x27 /* ' */ ||
    0xFF08 /* （ */ ||
    0xFF1A /* ： */ ||
    0xFF0C /* ， */ ||
    0xFF1B /* ； */ ||
    0x3001 /* 、 */ ||
    0x3002 /* 。 */ ||
    0x300C /* 「 */ ||
    0x300E /* 『 */ ||
    0x3010 /* 【 */ ||
    0x201C /* “ */ => true,
    _ => cu >= 0x4E00 && cu <= 0x9FFF, // CJK character directly before path, e.g. `位于/root/a.py`
  };
}

int _scanBareTokenEnd(String s, int start) {
  final n = s.length;
  var i = start;
  while (i < n) {
    final c = s.codeUnitAt(i);
    if (c <= 0x20 ||
        c == 0x22 /* " */ ||
        c == 0x27 /* ' */ ||
        c == 0x60 /* ` */ ||
        c == 0x28 /* ( */ ||
        c == 0x29 /* ) */ ||
        c == 0x5B /* [ */ ||
        c == 0x5D /* ] */ ||
        c == 0x7B /* { */ ||
        c == 0x7D /* } */ ||
        c == 0x3C /* < */ ||
        c == 0x3E /* > */ ||
        c == 0xFF08 /* （ */ ||
        c == 0xFF09 /* ） */ ||
        c == 0xFF0C /* ， */ ||
        c == 0xFF1B /* ； */ ||
        c == 0xFF1A /* ： */ ||
        c == 0x3001 /* 、 */ ||
        c == 0x3002 /* 。 */ ||
        c == 0x300C /* 「 */ ||
        c == 0x300D /* 」 */ ||
        c == 0x300E /* 『 */ ||
        c == 0x300F /* 』 */ ||
        c == 0x3010 /* 【 */ ||
        c == 0x3011 /* 】 */ ||
        c == 0xFF01 /* ！ */ ||
        c == 0xFF1F /* ？ */) {
      break;
    }
    i++;
  }
  return i;
}

int _trimTrailingPunctuation(String s, int start, int end) {
  var e = end;
  while (e > start) {
    final c = s.codeUnitAt(e - 1);
    if (c == 0x2E /* . */ ||
        c == 0x2C /* , */ ||
        c == 0x3B /* ; */ ||
        c == 0x3A /* : */ ||
        c == 0x21 /* ! */ ||
        c == 0x3F /* ? */) {
      e--;
    } else {
      break;
    }
  }
  return e;
}
