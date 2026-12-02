// In-app live preview for workspace `.html` files and loopback (`127.0.0.1` / `localhost`)
// dev servers, with automatic file-watch reload, bundled offline Eruda DevTools (MIT),
// and "Pick Element" (adapted from cccodroid's cc-pick.js, Apache-2.0) to drop a tapped
// element's CSS selector and HTML snippet straight into the chat composer.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../feel/feel.dart';
import '../../state/artifacts.dart';
import '../../state/composer_insert.dart';
import '../../state/workspace_state.dart';
import '../common/brief_notice.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Maximum file size served by the loopback preview proxy (16 MiB).
const _maxServedBytes = 16 * 1024 * 1024;
const _windowChunk = 2 * 1024 * 1024;

/// Cached offline Eruda bundle (`assets/vendor/eruda/eruda.js`, MIT).
Future<String>? _erudaSourceFuture;
Future<String> _loadErudaSource() => _erudaSourceFuture ??= rootBundle.loadString('assets/vendor/eruda/eruda.js');

/// Whether [uri] points to a local loopback dev server (`127.0.0.1`, `localhost`, `[::1]`).
bool isLoopbackPreviewUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

/// Formats a picked DOM element payload into a concise, actionable prompt snippet.
String formatPickedElementSnippet(Map<String, Object?> data, {String? sourceLabel}) {
  final sel = (data['sel'] as String? ?? '').trim();
  final tag = (data['tag'] as String? ?? '').trim();
  final html = (data['html'] as String? ?? '').trim();
  final text = (data['text'] as String? ?? '').trim();
  final page = (sourceLabel ?? (data['page'] as String? ?? '')).trim();
  final header = StringBuffer('页面元素');
  if (tag.isNotEmpty) header.write(' `<$tag>`');
  if (sel.isNotEmpty) header.write(' · 选择器 `$sel`');
  if (page.isNotEmpty) header.write('（$page）');
  final out = StringBuffer(header.toString());
  if (text.isNotEmpty) out.write('\n文字：$text');
  if (html.isNotEmpty) out.write('\n```html\n$html\n```');
  return out.toString();
}

/// Interactive element picker injected into the preview WebView.
/// Adapted from cccodroid's `cc-pick.js` (Apache-2.0) to talk directly to Flutter's
/// `DeepOsPick` JavaScriptChannel without polling.
const String _pickScript = r'''
(function () {
  if (window.__deepOsPick) return;
  var on = false, box = null, cur = null;
  function cssEsc(s) {
    return window.CSS && CSS.escape ? CSS.escape(s) : String(s).replace(/[^\w-]/g, "\\$&");
  }
  function selector(el) {
    var parts = [];
    for (var e = el; e && e.nodeType === 1 && e !== document.documentElement && parts.length < 5; e = e.parentElement) {
      if (e.id) { parts.unshift("#" + cssEsc(e.id)); break; }
      var s = e.tagName.toLowerCase();
      var cls = [].slice.call(e.classList).filter(function (c) { return !/^deepos-pick/.test(c); }).slice(0, 2);
      if (cls.length) s += "." + cls.map(cssEsc).join(".");
      var p = e.parentElement;
      if (p) {
        var same = [].filter.call(p.children, function (c) { return c.tagName === e.tagName; });
        if (same.length > 1) s += ":nth-of-type(" + (same.indexOf(e) + 1) + ")";
      }
      parts.unshift(s);
    }
    return parts.join(" > ");
  }
  function inDevtools(el) {
    return !!(el && el.closest && el.closest("#eruda, .eruda-container, [class^='eruda-']"));
  }
  function mark(el) {
    if (!box) {
      box = document.createElement("div");
      box.className = "deepos-pick-box";
      box.style.cssText = "position:fixed;z-index:2147483646;pointer-events:none;border:2px solid #2f7cf6;background:rgba(47,124,246,.14);border-radius:4px;transition:all .08s";
      document.documentElement.appendChild(box);
    }
    var r = el.getBoundingClientRect();
    box.style.left = r.left + "px";
    box.style.top = r.top + "px";
    box.style.width = r.width + "px";
    box.style.height = r.height + "px";
    box.style.display = "block";
  }
  function stop() {
    on = false;
    cur = null;
    if (box) box.style.display = "none";
    document.documentElement.style.cursor = "";
  }
  function target(e) {
    var t = e.touches && e.touches[0]
      ? document.elementFromPoint(e.touches[0].clientX, e.touches[0].clientY)
      : e.target;
    return t && t.nodeType === 1 && t !== box && !inDevtools(t) ? t : null;
  }
  function hover(e) {
    if (!on) return;
    var t = target(e);
    if (t) { cur = t; mark(t); }
  }
  function pick(e) {
    if (!on) return;
    var t = target(e) || cur;
    if (!t) return;
    e.preventDefault();
    e.stopPropagation();
    var html = t.outerHTML || "";
    if (html.length > 800) html = html.slice(0, 800) + "…";
    var text = (t.innerText || "").replace(/\s+/g, " ").trim().slice(0, 120);
    stop();
    var payload = JSON.stringify({
      sel: selector(t),
      tag: t.tagName.toLowerCase(),
      html: html,
      text: text,
      page: location.pathname,
      url: location.href
    });
    if (window.DeepOsPick && window.DeepOsPick.postMessage) {
      window.DeepOsPick.postMessage(payload);
    }
  }
  document.addEventListener("mousemove", hover, true);
  document.addEventListener("touchstart", hover, { capture: true, passive: true });
  document.addEventListener("touchmove", hover, { capture: true, passive: true });
  document.addEventListener("click", pick, true);
  window.__deepOsPick = {
    start: function () { on = true; document.documentElement.style.cursor = "crosshair"; },
    stop: stop
  };
})();
''';

/// Loopback HTTP server that proxies a workspace `.html` file and its relative sibling
/// assets over `WorkspaceSource` (works identically for local Ubuntu and remote hosts).
class _WorkspaceHtmlServer {
  _WorkspaceHtmlServer._(this._server, this._token, this._entryName);

  final HttpServer _server;
  final String _token;
  final String _entryName;

  Uri get entryUri => Uri.parse('http://127.0.0.1:${_server.port}/$_token/${Uri.encodeComponent(_entryName)}');

  static Future<_WorkspaceHtmlServer> start({
    required WorkspaceSource Function() sourceOf,
    required String filePath,
  }) async {
    final normalized = filePath.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final baseDir = slash < 0 ? '' : (slash == 0 ? '/' : normalized.substring(0, slash));
    final entryName = slash < 0 ? normalized : normalized.substring(slash + 1);

    final rand = Random.secure();
    final token = List.generate(16, (_) => rand.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    unawaited(_serveLoop(server, token, baseDir, sourceOf));
    return _WorkspaceHtmlServer._(server, token, entryName);
  }

  static Future<void> _serveLoop(
    HttpServer server,
    String token,
    String baseDir,
    WorkspaceSource Function() sourceOf,
  ) async {
    final prefix = '/$token/';
    await for (final req in server) {
      try {
        final rawPath = req.uri.path;
        if (req.method != 'GET' && req.method != 'HEAD') {
          req.response
            ..statusCode = HttpStatus.methodNotAllowed
            ..close();
          continue;
        }
        if (!rawPath.startsWith(prefix)) {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..close();
          continue;
        }
        final relEncoded = rawPath.substring(prefix.length);
        final relDecoded = Uri.decodeComponent(relEncoded);
        final resolved = _resolveRelative(baseDir, relDecoded);
        if (resolved == null) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..close();
          continue;
        }
        final source = sourceOf();
        final bytes = await _readAllBytes(source, resolved);
        if (bytes == null) {
          req.response
            ..statusCode = HttpStatus.notFound
            ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
            ..write('Not found');
          await req.response.close();
          continue;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, _contentTypeOf(resolved));
        req.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        req.response.headers.contentLength = bytes.length;
        if (req.method != 'HEAD') req.response.add(bytes);
        await req.response.close();
      } catch (_) {
        try {
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
        } catch (_) {}
      }
    }
  }

  /// Resolves [rel] under [baseDir], supporting relative subdirs and `../` inside workspace.
  static String? _resolveRelative(String baseDir, String rel) {
    final clean = rel.replaceAll('\\', '/');
    if (clean.contains('\x00') || clean.startsWith('/')) return null;
    final parts = <String>[
      if (baseDir.isNotEmpty && baseDir != '/') ...baseDir.split('/').where((s) => s.isNotEmpty),
      ...clean.split('/').where((s) => s.isNotEmpty && s != '.'),
    ];
    final out = <String>[];
    for (final seg in parts) {
      if (seg == '..') {
        if (out.isEmpty) return null;
        out.removeLast();
      } else {
        out.add(seg);
      }
    }
    if (out.isEmpty) return null;
    return baseDir.startsWith('/') ? '/${out.join('/')}' : out.join('/');
  }

  static Future<Uint8List?> _readAllBytes(WorkspaceSource source, String path) async {
    try {
      final builder = BytesBuilder(copy: false);
      var offset = 0;
      while (offset < _maxServedBytes) {
        final chunk = await source.readWindow(path, offset: offset, length: _windowChunk);
        if (chunk.data.isNotEmpty) {
          builder.add(chunk.data);
          offset += chunk.data.length;
        }
        if (chunk.eof || chunk.data.isEmpty) break;
      }
      return builder.takeBytes();
    } catch (_) {
      return null;
    }
  }

  static String _contentTypeOf(String path) {
    final lower = path.toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot < 0 ? '' : lower.substring(dot + 1);
    return switch (ext) {
      'html' || 'htm' => 'text/html; charset=utf-8',
      'css' => 'text/css; charset=utf-8',
      'js' || 'mjs' => 'application/javascript; charset=utf-8',
      'json' || 'map' => 'application/json; charset=utf-8',
      'svg' => 'image/svg+xml',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'ico' => 'image/x-icon',
      'woff' => 'font/woff',
      'woff2' => 'font/woff2',
      'ttf' => 'font/ttf',
      'otf' => 'font/otf',
      'wasm' => 'application/wasm',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'mp4' => 'video/mp4',
      'webm' => 'video/webm',
      'txt' || 'md' => 'text/plain; charset=utf-8',
      _ => 'application/octet-stream',
    };
  }

  Future<void> close() => _server.close(force: true);
}

/// Live HTML & localhost preview page with offline Eruda DevTools and Pick Element.
class HtmlLivePreviewPage extends ConsumerStatefulWidget {
  /// Preview a workspace `.html` / `.htm` artifact with hot-reload when [revision] changes.
  const HtmlLivePreviewPage.workspace({
    super.key,
    required String this.sessionId,
    required Artifact this.artifact,
    required this.revision,
    this.gone = false,
    this.where,
    this.actions = const [],
    this.onShowSource,
  }) : initialUri = null;

  /// Preview a local loopback dev server URL (`http://127.0.0.1:<port>/...`).
  const HtmlLivePreviewPage.url({
    super.key,
    required Uri this.initialUri,
    this.sessionId,
  }) : artifact = null,
       revision = 0,
       gone = false,
       where = null,
       actions = const [],
       onShowSource = null;

  final String? sessionId;
  final Artifact? artifact;
  final Uri? initialUri;
  final int revision;
  final bool gone;
  final String? where;
  final List<Widget> actions;
  final VoidCallback? onShowSource;

  @override
  ConsumerState<HtmlLivePreviewPage> createState() => _HtmlLivePreviewPageState();
}

class _HtmlLivePreviewPageState extends ConsumerState<HtmlLivePreviewPage> {
  WebViewController? _controller;
  _WorkspaceHtmlServer? _server;
  bool _loading = true;
  bool _devtoolsOn = false;
  bool _picking = false;
  String? _error;
  String _currentUrl = '';

  String get _title => widget.artifact?.name ?? widget.initialUri?.host ?? '网页预览';
  String get _subtitle {
    if (widget.artifact != null) return widget.artifact!.description ?? widget.where ?? widget.artifact!.path;
    return _currentUrl.isNotEmpty ? _currentUrl : (widget.initialUri?.toString() ?? '');
  }

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void didUpdateWidget(HtmlLivePreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.artifact != null && oldWidget.revision != widget.revision && !widget.gone) {
      unawaited(_reload(hot: true));
    }
  }

  @override
  void dispose() {
    unawaited(_server?.close());
    super.dispose();
  }

  Future<void> _init() async {
    try {
      Uri target;
      if (widget.initialUri case final uri?) {
        target = uri;
      } else {
        final sessionId = widget.sessionId!;
        final artifact = widget.artifact!;
        if (ref.read(workspaceSourceProvider(sessionId)) == null) {
          if (mounted) setState(() => _error = '当前未连接到引擎，无法读取文件');
          return;
        }
        final server = await _WorkspaceHtmlServer.start(
          sourceOf: () {
            final src = ref.read(workspaceSourceProvider(sessionId));
            if (src == null) throw StateError('offline');
            return src;
          },
          filePath: artifact.path,
        );
        if (!mounted) {
          unawaited(server.close());
          return;
        }
        _server = server;
        target = server.entryUri;
      }

      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.white)
        ..addJavaScriptChannel('DeepOsPick', onMessageReceived: _onPicked)
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageStarted: (url) {
              if (!mounted) return;
              setState(() {
                _loading = true;
                _picking = false;
                if (widget.initialUri != null) _currentUrl = url;
              });
            },
            onPageFinished: (url) {
              if (!mounted) return;
              setState(() {
                _loading = false;
                if (widget.initialUri != null) _currentUrl = url;
              });
              unawaited(_syncInjectedTools());
            },
            onWebResourceError: (err) {
              if (!mounted || err.isForMainFrame != true) return;
              setState(() {
                _loading = false;
                _error = err.description.isNotEmpty ? err.description : '页面加载失败';
              });
            },
          ),
        );

      if (!mounted) return;
      setState(() {
        _controller = controller;
        _error = null;
      });
      await controller.loadRequest(target);
    } catch (e) {
      if (mounted) setState(() => _error = '预览启动失败：$e');
    }
  }

  Future<void> _syncInjectedTools() async {
    final c = _controller;
    if (c == null) return;
    try {
      await c.runJavaScript(_pickScript);
      if (_devtoolsOn) await _enableEruda(c, showPanel: false);
    } catch (_) {}
  }

  Future<void> _enableEruda(WebViewController c, {required bool showPanel}) async {
    final hasEruda = await c.runJavaScriptReturningResult('typeof window.eruda !== "undefined"');
    if (hasEruda != true && hasEruda != 'true') {
      final src = await _loadErudaSource();
      await c.runJavaScript(src);
    }
    await c.runJavaScript(
      showPanel
          ? 'if (window.eruda) { if (!window.__deepOsErudaInit) { window.eruda.init(); window.__deepOsErudaInit = true; } window.eruda.show(); }'
          : 'if (window.eruda && !window.__deepOsErudaInit) { window.eruda.init(); window.__deepOsErudaInit = true; }',
    );
  }

  Future<void> _toggleDevtools() async {
    final c = _controller;
    if (c == null) return;
    Feel.moment(Haptic.tap);
    final next = !_devtoolsOn;
    setState(() => _devtoolsOn = next);
    try {
      if (next) {
        await _enableEruda(c, showPanel: true);
      } else {
        await c.runJavaScript(
          'if (window.eruda) { try { window.eruda.hide(); window.eruda.destroy(); } catch (e) {} window.__deepOsErudaInit = false; }',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _devtoolsOn = false);
    }
  }

  Future<void> _togglePick() async {
    final c = _controller;
    if (c == null) return;
    Feel.moment(Haptic.tap);
    final next = !_picking;
    setState(() => _picking = next);
    try {
      await c.runJavaScript(_pickScript);
      await c.runJavaScript(next ? 'window.__deepOsPick && window.__deepOsPick.start();' : 'window.__deepOsPick && window.__deepOsPick.stop();');
      if (next && mounted) {
        ScaffoldMessenger.maybeOf(context)?.showBriefNotice('点一下页面里的任意元素，将自动填入输入框');
      }
    } catch (_) {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _onPicked(JavaScriptMessage message) {
    if (!mounted) return;
    setState(() => _picking = false);
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map) return;
      final data = {for (final e in decoded.entries) '${e.key}': e.value};
      final sourceLabel = widget.artifact?.path ?? (_currentUrl.isNotEmpty ? _currentUrl : widget.initialUri?.toString());
      final snippet = formatPickedElementSnippet(data, sourceLabel: sourceLabel);
      Feel.moment(Haptic.send);
      ref.read(composerInsertProvider.notifier).request(
        ComposerInsert.snippet(snippet, sessionId: widget.sessionId),
      );
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      } else {
        ScaffoldMessenger.maybeOf(context)?.showBriefNotice('已填入输入框');
      }
    } catch (_) {}
  }

  Future<void> _reload({bool hot = false}) async {
    final c = _controller;
    if (c == null) return;
    if (!hot) Feel.moment(Haptic.tap);
    setState(() {
      _error = null;
      _picking = false;
    });
    await c.reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final bottom = MediaQuery.paddingOf(context).bottom;

    final barActions = <Widget>[
      if (widget.onShowSource != null)
        GlassIconButton(
          icon: AppIcons.code,
          tooltip: '查看源码',
          onPressed: widget.onShowSource,
        ),
      GlassIconButton(
        icon: Icons.ads_click_rounded,
        tooltip: _picking ? '取消选取元素' : '点选元素填入输入框',
        onPressed: _controller == null || widget.gone ? null : _togglePick,
      ),
      GlassIconButton(
        icon: Icons.bug_report_outlined,
        tooltip: _devtoolsOn ? '关闭调试器 (Eruda)' : '打开调试器 (Eruda)',
        onPressed: _controller == null || widget.gone ? null : _toggleDevtools,
      ),
      GlassIconButton(
        icon: Icons.refresh_rounded,
        tooltip: '刷新',
        onPressed: _controller == null || widget.gone ? null : () => _reload(),
      ),
      if (widget.initialUri case final uri?)
        GlassIconButton(
          icon: Icons.open_in_browser_rounded,
          tooltip: '在外部浏览器打开',
          onPressed: () => launchUrl(uri, mode: LaunchMode.externalApplication),
        ),
      ...widget.actions,
    ];

    Widget content;
    if (widget.gone) {
      content = const Center(child: Text('文件已被删除'));
    } else if (_error case final err?) {
      content = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.error, size: 32, color: theme.colorScheme.error),
              const SizedBox(height: 12),
              Text(err, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: _init, child: const Text('重试')),
            ],
          ),
        ),
      );
    } else if (_controller == null) {
      content = Center(
        child: SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(strokeWidth: 2, color: dsh.textTertiary),
        ),
      );
    } else {
      content = Stack(
        children: [
          Positioned.fill(child: WebViewWidget(controller: _controller!)),
          if (_loading)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_picking)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12 + bottom,
              child: Material(
                color: theme.colorScheme.primaryContainer.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(14),
                elevation: 2,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(
                    children: [
                      Icon(Icons.ads_click_rounded, size: 18, color: theme.colorScheme.onPrimaryContainer),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '选取模式：轻点页面元素即可将选择器与 HTML 填入输入框',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onPrimaryContainer),
                        ),
                      ),
                      TextButton(onPressed: _togglePick, child: const Text('取消')),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: theme.scaffoldBackgroundColor.withValues(alpha: 0.92),
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
            if (_subtitle.isNotEmpty)
              Text(
                _subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppType.mono(size: 11, height: 1.2, color: dsh.textTertiary),
              ),
          ],
        ),
        actions: barActions,
      ),
      body: Padding(
        padding: EdgeInsets.only(top: top),
        child: content,
      ),
    );
  }
}
