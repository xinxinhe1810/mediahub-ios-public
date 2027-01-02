import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../api/mediahub_api.dart';
import '../player/webview_image_resolver.dart';
import '../services/disk_image_cache.dart';
import '../services/image_decode.dart';
import '../services/route_prefs.dart';
import 'disk_image.dart';
import 'img_placeholder.dart';

/// 图片加载骨架 + 路由 tag（直连 / 代理 / 本地）；直连失败自动带 direct=0 回退代理并改 tag。
class RouteImage extends StatefulWidget {
  final String src;
  final String url;
  final BoxFit fit;
  final int? cacheWidth;
  final Widget? errorWidget;

  /// 加载中占位（默认灰色骨架；图集网格可传统一占位 widget）。
  final Widget? placeholder;

  /// 全局图片自愈广播：放大图原图加载成功后通知，失败的缩略图自动重试。
  static final ValueNotifier<int> healTick = ValueNotifier<int>(0);
  static void broadcastHeal() => healTick.value++;

  /// 测试注入：模拟唯一 WebView 槽位已被其它图片占用（验证 busy 上报）。
  static bool debugForceWebViewBusy = false;

  const RouteImage({
    super.key,
    required this.src,
    required this.url,
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.errorWidget,
    this.placeholder,
  });

  @override
  State<RouteImage> createState() => _RouteImageState();
}

class _RouteImageState extends State<RouteImage> {
  late String _cur;
  String _route = '';
  bool _failed = false;
  bool _loaded = false;
  Timer? _slowTimer;
  Timer? _webTimer;
  WebViewController? _webCtrl;
  Uint8List? _webBytes;
  bool _webBusy = false;
  bool _webSlotHeld = false;
  int _resolveSeq = 0;
  int _webAttempt = 0;
  int _decodeRetry = 0;
  int _retryNonce = 0;
  bool _retrying = false;
  DateTime? _t0;
  bool _reported = false;
  bool _errReported = false;

  @override
  void initState() {
    super.initState();
    _cur = MediaHubApi.imageUrl(widget.url);
    _route = MediaHubApi.localImageRoute(_cur);
    _resolveRoute();
    RouteImage.healTick.addListener(_onHealTick);
  }

  @override
  void didUpdateWidget(covariant RouteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url || widget.src != oldWidget.src) {
      _resolveSeq++;
      _webAttempt++;
      _webTimer?.cancel();
      _webCtrl = null;
      _webBusy = false;
      _webBytes = null;
      _releaseWebSlot();
      _cur = MediaHubApi.imageUrl(widget.url);
      _failed = false;
      _loaded = false;
      _reported = false;
      _errReported = false;
      _decodeRetry = 0;
      _t0 = null;
      _slowTimer?.cancel();
      _route = MediaHubApi.localImageRoute(_cur);
      _resolveRoute();
    }
  }

  String _urlForRoute(String route) {
    if (route == 'proxy') {
      final p = MediaHubApi.proxyImageUrl(widget.url);
      if (p.isNotEmpty) return p;
    }
    return MediaHubApi.imageUrl(widget.url);
  }

  Future<void> _resolveRoute() async {
    if (_route.isNotEmpty) return;
    final seq = ++_resolveSeq;
    final manual = await RoutePrefs.manualImg(widget.src);
    if (!mounted || seq != _resolveSeq) return;
    if (manual != null && !widget.url.contains('/files/')) {
      final next = manual == 'proxy' ? _urlForRoute('proxy') : _withoutDirect(_urlForRoute('direct'));
      if (next.isNotEmpty && mounted) {
        setState(() {
          _cur = next;
          _route = manual;
          _t0 = DateTime.now();
          _reported = false;
          _loaded = false;
        });
        _scheduleDirectTimeout();
        return;
      }
    }
    final r = await MediaHubApi.instance.imageRoute(widget.src, widget.url);
    if (mounted && seq == _resolveSeq && _route.isEmpty) {
      setState(() {
        _route = r;
        _cur = _urlForRoute(r);
        _t0 = DateTime.now();
        _reported = false;
      });
      _scheduleDirectTimeout();
    }
  }

  String _withoutDirect(String u) {
    final uri = Uri.tryParse(u);
    if (uri == null) return u;
    final q = Map<String, String>.from(uri.queryParameters)..remove('direct');
    return uri.replace(queryParameters: q.isEmpty ? null : q).toString();
  }

  void _report(bool ok) {
    if (_reported) return;
    if (_route != 'direct' && _route != 'proxy') return;
    _reported = true;
    final ms = _t0 == null ? 0 : DateTime.now().difference(_t0!).inMilliseconds;
    MediaHubApi.instance.reportRoute(widget.src, 'img', _route, ms, ok);
  }

  Future<void> _clearManual() async {
    await RoutePrefs.setManualImg(widget.src, null);
    if (!mounted) return;
    MediaHubApi.clearImageRouteCache(widget.src);
    _webAttempt++;
    _webTimer?.cancel();
    _webCtrl = null;
    _webBusy = false;
    _webBytes = null;
    _releaseWebSlot();
    setState(() {
      _cur = MediaHubApi.imageUrl(widget.url);
      _route = MediaHubApi.localImageRoute(_cur);
      _loaded = false;
      _failed = false;
      _decodeRetry = 0;
      _t0 = null;
      _reported = false;
      _errReported = false;
    });
    if (_route.isEmpty) _resolveRoute();
  }

  Future<void> _retry() async {
    if (_retrying) return;
    _retrying = true;
    _slowTimer?.cancel();
    _webAttempt++;
    _webTimer?.cancel();
    _webCtrl = null;
    _webBusy = false;
    _webBytes = null;
    _releaseWebSlot();
    try {
      final cw = widget.cacheWidth;
      await DiskImageCache.delete(widget.src, _cur, w: cw);
    } catch (_) {}
    if (!mounted) { _retrying = false; return; }
    setState(() {
      _retryNonce++;
      _failed = false;
      _loaded = false;
      _decodeRetry = 0;
      _reported = false;
      _errReported = false;
      _cur = MediaHubApi.imageUrl(widget.url);
      _route = MediaHubApi.localImageRoute(_cur);
      _t0 = null;
    });
    _retrying = false;
    if (_route.isEmpty) _resolveRoute();
  }

  Future<void> _toggleManual() async {
    if (widget.src.isEmpty || _route == 'local' || widget.url.contains('/files/')) return;
    final target = _route == 'direct' ? 'proxy' : 'direct';
    await RoutePrefs.setManualImg(widget.src, target);
    if (!mounted) return;
    final next = target == 'proxy' ? _urlForRoute('proxy') : _withoutDirect(_urlForRoute('direct'));
    _webAttempt++;
    _webTimer?.cancel();
    _webCtrl = null;
    _webBusy = false;
    _webBytes = null;
    _releaseWebSlot();
    setState(() {
      _route = target;
      if (next.isNotEmpty) _cur = next;
      _loaded = false;
      _failed = false;
      _decodeRetry = 0;
      _t0 = DateTime.now();
      _reported = false;
      _errReported = false;
    });
    _slowTimer?.cancel();
    _scheduleDirectTimeout();
  }

  void _scheduleDirectTimeout() {
    _slowTimer?.cancel();
    if (_route != 'direct') return;
    _slowTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !_loaded && _route == 'direct') _fallbackToProxy();
    });
  }

  void _fallbackToProxy() {
    _report(false);
    MediaHubApi.noteImageFallback(widget.src);
    final next = _fallback(_cur);
    if (next.isEmpty) {
      _startWebView();
      return;
    }
    if (mounted) {
      setState(() {
        _cur = next;
        _route = 'proxy';
        _failed = false;
        _loaded = false;
        _decodeRetry = 0;
        _t0 = DateTime.now();
        _reported = false;
        _errReported = false;
      });
    }
  }

  @override
  void dispose() {
    RouteImage.healTick.removeListener(_onHealTick);
    _slowTimer?.cancel();
    _webTimer?.cancel();
    _webBusy = false;
    _releaseWebSlot();
    _webCtrl = null;
    super.dispose();
  }

  String _fallback(String u) {
    if (u.isEmpty || u.contains('direct=0')) return '';
    if (u.contains('/api/img?') || u.contains('/api/plugins/img?') || u.contains('/api/s/img?')) {
      return u + (u.contains('?') ? '&' : '?') + 'direct=0';
    }
    final p = MediaHubApi.proxyImageUrl(u);
    return p == u ? '' : p;
  }

  String get _label {
    switch (_route) {
      case 'direct':
        return 'CDN';
      case 'local':
        return '本地';
      case 'webview':
        return 'WebView';
      default:
        return '代理';
    }
  }

  Color get _tagFg {
    if (_route == 'direct') return const Color(0xFF9FE3B4);
    if (_route == 'local') return const Color(0xFFCFE4FF);
    if (_route == 'webview') return const Color(0xFFE0C8FF);
    return const Color(0xFFFFD08A);
  }

  Widget _skeleton() {
    final custom = widget.placeholder;
    if (custom != null) return custom;
    return Container(
      color: const Color(0xFFE3EBE8),
      alignment: Alignment.bottomRight,
      child: _route.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.all(5),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: (_route == 'direct' || _route == 'proxy') ? _toggleManual : null,
                onLongPress: _clearManual,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0x9E000000),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _label,
                    style: TextStyle(fontSize: 8, height: 1, fontWeight: FontWeight.w600, color: _tagFg),
                  ),
                ),
              ),
            ),
    );
  }

  /// 图片最终失败：匿名上报一次（只含 src/route/status/kind/url，不带用户/设备信息）。
  void _reportImgErr(String status) {
    if (_errReported) return;
    _errReported = true;
    final url = _cur.isNotEmpty ? _cur : MediaHubApi.imageUrl(widget.url);
    unawaited(MediaHubApi.instance.imgErrorReport(
      src: widget.src,
      route: _route.isEmpty ? 'proxy' : _route,
      status: status,
      url: url,
    ));
  }

  void _onError() {
    _report(false);
    if (_route == 'direct') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _fallbackToProxy();
      });
      return;
    }
    if (_route == 'local') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() => _failed = true);
          _reportImgErr('decode');
        }
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_failed) _startWebView();
    });
  }

  /// 解码失败自愈：删掉该 (src,url,w) 缓存文件并自动绕过磁盘重试一次；仍失败再走原有路由/WebView 兜底。
  void _onDecodeError(int? cw) {
    if (_decodeRetry == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await DiskImageCache.delete(widget.src, _cur, w: cw);
        if (!mounted) return;
        setState(() {
          _decodeRetry = 1;
          _loaded = false;
          _failed = false;
        });
      });
      return;
    }
    _onError();
  }

  static int _activeWebViews = 0;

  void _releaseWebSlot() {
    if (!_webSlotHeld) return;
    _webSlotHeld = false;
    if (_activeWebViews > 0) _activeWebViews--;
  }

  Future<void> _startWebView() async {
    if (_webBusy || !mounted || _webBytes != null) return;
    _webBusy = true;
    _failed = false;
    final attempt = ++_webAttempt;
    final allowed = await MediaHubApi.instance.imageWebviewAllowed(widget.src);
    if (attempt != _webAttempt) return;
    if (!allowed || !mounted) {
      _webBusy = false;
      if (mounted) setState(() { _failed = true; if (_route == 'webview') _route = 'proxy'; });
      _reportImgErr('webview_denied');
      return;
    }
    if (RouteImage.debugForceWebViewBusy || _activeWebViews >= 1) {
      _webBusy = false;
      if (mounted) setState(() { _failed = true; if (_route == 'webview') _route = 'proxy'; });
      _reportImgErr('webview_busy');
      return;
    }
    _activeWebViews++;
    _webSlotHeld = true;
    _route = 'webview';
    final url = MediaHubApi.imageUrl(widget.url);
    try {
      late final WebViewController c;
      c = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0x00000000))
        ..setNavigationDelegate(NavigationDelegate(
          onNavigationRequest: (r) {
            try {
              final target = Uri.parse(url);
              final req = Uri.parse(r.url);
              if (req.host == target.host) return NavigationDecision.navigate;
            } catch (_) {}
            return NavigationDecision.prevent;
          },
          onPageFinished: (_) async {
            if (!mounted || attempt != _webAttempt || !identical(_webCtrl, c)) return;
            try {
              final raw = await c.runJavaScriptReturningResult(WebViewImageResolver.extractScript);
              final bytes = WebViewImageResolver.decodeResult(raw);
              if (!mounted || attempt != _webAttempt || !identical(_webCtrl, c)) return;
              if (bytes != null && bytes.isNotEmpty) {
                if (mounted) {
                  setState(() {
                    _webBytes = bytes;
                    _webBusy = false;
                    _route = 'webview';
                    _failed = false;
                  });
                }
                _webTimer?.cancel();
                _webCtrl = null;
                _webBusy = false;
                _releaseWebSlot();
                return;
              }
            } catch (_) {}
            _webFailed(attempt);
          },
          onWebResourceError: (e) { if (e.isForMainFrame == true) _webFailed(attempt); },
        ));
      _webCtrl = c;
      c.loadRequest(Uri.parse(url));
      _webTimer?.cancel();
      _webTimer = Timer(const Duration(seconds: 12), () => _webFailed(attempt));
      setState(() {});
    } catch (_) {
      _webBusy = false;
      _route = 'proxy';
      _failed = true;
      _releaseWebSlot();
      _reportImgErr('webview_error');
    }
  }

  void _webFailed([int? attempt]) {
    if (!mounted) return;
    if (attempt != null && attempt != _webAttempt) return;
    if (_loaded) return;
    if (!_webBusy && _failed) return;
    _webTimer?.cancel();
    _webCtrl = null;
    _releaseWebSlot();
    if (mounted) setState(() {
      _webBusy = false;
      _failed = true;
    });
    // WebView 兜底也失败 = 最终失败，上报一次
    if (!_loaded && _failed) _reportImgErr('webview');
  }

  String get _routeTagText => _route == 'local' ? '本地' : (_route == 'direct' ? '直连' : 'CDN');

  Widget _withRouteTag(Widget child) {
    // 加载完成后不再压封面（源站封面自带 tag），只在加载期放左下角提示路径
    if (_route.isEmpty || _loaded) return child;
    final bg = _route == 'local'
        ? const Color(0xB8145C48)
        : (_route == 'direct' ? const Color(0x8F0A0E16) : const Color(0xB2244070));
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        Positioned(
          left: 6,
          bottom: 6,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
              child: Text(
                _routeTagText,
                style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w600, height: 1.15),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _onHealTick() {
    if (!mounted || !_failed || _retrying) return;
    _retry();
  }

  @override
  Widget build(BuildContext context) {
    if (_cur.isEmpty) {
      return widget.errorWidget ?? const ImgPlaceholder.failed(iconSize: 20);
    }
    if (_webBytes != null) {
      return _withRouteTag(Image.memory(_webBytes!, fit: widget.fit, gaplessPlayback: true));
    }
    if (_webBusy && _webCtrl != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _skeleton(),
          Opacity(
            opacity: 0,
            child: SizedBox(width: 2, height: 2, child: WebViewWidget(controller: _webCtrl!)),
          ),
        ],
      );
    }
    if (_failed) {
      return widget.errorWidget ?? const ImgPlaceholder.failed(iconSize: 20);
    }
    return LayoutBuilder(
      builder: (ctx, constraints) {
        // 列表图片降分辨率解码（v4.3）：按布局宽度 × DPR 估算 cacheWidth，避免原图解码卡主线程
        final int? cw = widget.cacheWidth ??
            (constraints.maxWidth.isFinite && constraints.maxWidth > 0
                ? ImageDecode.cacheWidthForCard(constraints.maxWidth, dpr: MediaQuery.maybeOf(ctx)?.devicePixelRatio ?? 2.0)
                : null);
        return Image(
          // v4.3: 优先读磁盘 LRU 图片缓存（cacheDir/mh_img），miss 再下载并落盘
          image: ResizeImage(
            DiskImage(src: widget.src, url: _cur, cacheWidth: cw, retry: _decodeRetry),
            width: cw,
            policy: ResizeImagePolicy.fit,
          ),
          key: ValueKey('$_cur#$_decodeRetry#$_retryNonce'),
          fit: widget.fit,
          gaplessPlayback: true,
      frameBuilder: (_, child, frame, wasSync) {
        if (wasSync || frame != null) {
          _slowTimer?.cancel();
          _loaded = true;
          _report(true);
          return _withRouteTag(child);
        }
        return _skeleton();
      },
      loadingBuilder: (_, child, progress) {
        if (progress == null) return child;
        return _skeleton();
      },
      errorBuilder: (_, __, ___) {
        _onDecodeError(cw);
        return _skeleton();
      },
        );
      },
    );
  }
}
