import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../theme/tokens.dart';
import '../widgets/privacy_eye.dart';
import '../widgets/route_image.dart';

class ImageViewerPage extends StatefulWidget {
  /// 测试/诊断：每次发起图片请求时回调（kind: thumb | orig）。
  static void Function(String kind, String url)? debugOnRequest;

  final List<String> images;
  final int initialIndex;
  final String title;
  final ValueChanged<int>? onOpenChild;
  final bool Function(int index)? hasChildAt;
  const ImageViewerPage({
    super.key,
    required this.images,
    this.initialIndex = 0,
    this.title = '',
    this.onOpenChild,
    this.hasChildAt,
  });

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> with SingleTickerProviderStateMixin {
  late final PageController _pageController;
  AnimationController? _bounceCtrl;
  int? _bounceIdx;
  late int _index;
  double _zoom = 1;
  final Map<int, TransformationController> _tcs = {};
  final Map<int, Offset> _doubleTapPos = {};
  bool _showUi = true;
  Timer? _hideTimer;
  double _dragDown = 0;
  final Set<int> _origRequested = {};
  final Set<int> _origReadyIds = {};
  final Set<int> _origFailedIds = {};
  final Map<int, int> _origAttempt = {};

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.images.isEmpty ? 0 : widget.images.length - 1);
    _pageController = PageController(initialPage: _index);
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _bounceCtrl?.dispose();
    for (final tc in _tcs.values) { tc.dispose(); }
    _pageController.dispose();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showUi = false);
    });
  }

  void _loadOriginal({bool force = false}) {
    if (_origReadyIds.contains(_index)) return;
    if (_origRequested.contains(_index) && !force) return;
    setState(() {
      _origFailedIds.remove(_index);
      if (force) {
        _origReadyIds.remove(_index);
        _origAttempt[_index] = (_origAttempt[_index] ?? 0) + 1;
      }
      _origRequested.add(_index);
    });
  }

  void _toggleUi() {
    setState(() => _showUi = !_showUi);
    if (_showUi) _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final drag = _dragDown.clamp(0.0, 520.0);
    final bgAlpha = (1.0 - (drag / 420.0)).clamp(0.0, 1.0);
    return AppStatusBar(
      light: true,
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleUi,
        onVerticalDragStart: (_) => _dragDown = 0,
        onVerticalDragUpdate: (d) {
          if (_zoom > 1.02) return;
          setState(() => _dragDown = (_dragDown + d.delta.dy).clamp(-40.0, 520.0));
        },
        onVerticalDragEnd: (d) {
          if (_zoom > 1.02) return;
          final v = d.primaryVelocity ?? 0;
          if (_dragDown > 110 || v > 320) {
            Navigator.of(context).maybePop();
          } else {
            setState(() => _dragDown = 0);
          }
        },
        onVerticalDragCancel: () => setState(() => _dragDown = 0),
        child: Container(
          color: Colors.black.withValues(alpha: bgAlpha),
          child: Stack(
          fit: StackFit.expand,
          children: [
            Transform.translate(
              offset: Offset(0, drag),
              child: Transform.scale(
                scale: (1.0 - drag / 1800.0).clamp(0.86, 1.0),
                child: Opacity(
                  opacity: (0.45 + bgAlpha * 0.55).clamp(0.0, 1.0),
                  child: PageView.builder(
                    controller: _pageController,
                    physics: _zoom > 1.02 ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
                    itemCount: widget.images.length,
                    onPageChanged: (i) {
                      final old = _index;
                      _resetZoom(old);
                      _resetZoom(i);
                      setState(() {
                        _index = i;
                        _zoom = 1;
                      });
                    },
                    itemBuilder: (_, i) => _page(i, widget.images[i]),
                  ),
                ),
              ),
            ),
            // 左上角返回
            Positioned(
              left: 8,
              top: MediaQuery.of(context).padding.top + 4,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: _showUi ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !_showUi,
                  child: _glassButton(Icons.arrow_back_ios_new_rounded, () => Navigator.of(context).maybePop()),
                ),
              ),
            ),
            // 右上角蒙层
            Positioned(
              right: 10,
              top: MediaQuery.of(context).padding.top + 4,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: _showUi ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !_showUi,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _glassTextButton(
                        (_origReadyIds.contains(_index) && !_origFailedIds.contains(_index))
                            ? '原图 ✓'
                            : (_origRequested.contains(_index) && !_origFailedIds.contains(_index)
                                ? '原图加载中…'
                                : '原图'),
                        () => _loadOriginal(force: true),
                        key: const ValueKey('viewer-orig-btn'),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 18 + MediaQuery.of(context).padding.bottom,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: _showUi ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !_showUi,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.onOpenChild != null && (widget.hasChildAt == null || widget.hasChildAt!(_index))) ...[
                        _glassTextButton('进入详情 ›', () => widget.onOpenChild!(_index)),
                        const SizedBox(height: 10),
                      ],
                      IgnorePointer(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.images.length > 1)
                              Text('${_index + 1} / ${widget.images.length}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                            const SizedBox(height: 8),
                            Text(
                              _zoom > 1.02 ? '放大中 · 单指拖动看细节 · 双击恢复后可左右切图' : '左右切图 · 双指缩放（可捏小回弹）· 双击 2.5x 放大/恢复 · 下滑关闭',
                              style: const TextStyle(color: Colors.white38, fontSize: 10),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              (_origReadyIds.contains(_index) && !_origFailedIds.contains(_index))
                                  ? '当前：原图'
                                  : (_origFailedIds.contains(_index) ? '当前：缩略图（原图加载失败）' : '当前：缩略图'),
                              style: const TextStyle(color: Colors.white54, fontSize: 10),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
      ),
    );
  }

  double _scaleOf(int idx) {
    final tc = _tcs[idx];
    if (tc == null) return 1;
    final s = tc.value.getMaxScaleOnAxis();
    return s.isFinite ? s : 1;
  }

  void _resetZoom(int idx, {bool animate = false}) {
    final tc = _tcs[idx];
    if (tc == null) {
      if (_zoom != 1) setState(() => _zoom = 1);
      return;
    }
    if (animate) {
      _bounceToIdentity(idx, tc);
    } else {
      tc.value = Matrix4.identity();
    }
    if (_zoom != 1) setState(() => _zoom = 1);
  }

  /// 捏合到 1x 以下松手后回弹到 1x（180ms easeOut）。
  void _bounceToIdentity(int idx, TransformationController tc) {
    _bounceCtrl?.dispose();
    final ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 180));
    _bounceCtrl = ctrl;
    _bounceIdx = idx;
    final anim = Matrix4Tween(begin: tc.value.clone(), end: Matrix4.identity())
        .animate(CurvedAnimation(parent: ctrl, curve: Curves.easeOut));
    ctrl.addListener(() {
      if (_bounceIdx == idx && _tcs[idx] == tc) tc.value = anim.value;
    });
    ctrl.forward();
  }

  void _cancelBounce() {
    _bounceCtrl?.stop();
    _bounceCtrl?.dispose();
    _bounceCtrl = null;
    _bounceIdx = null;
  }

  void _doubleTap(int idx) {
    _cancelBounce();
    final tc = _tcs.putIfAbsent(idx, () => TransformationController());
    if (_scaleOf(idx) > 1.05) {
      _resetZoom(idx);
      return;
    }
    final size = MediaQuery.of(context).size;
    final pos = _doubleTapPos[idx] ?? Offset(size.width / 2, size.height / 2);
    const target = 2.5;
    final m = Matrix4.identity()
      ..translate(pos.dx * (1 - target), pos.dy * (1 - target))
      ..scale(target, target);
    tc.value = m;
    setState(() => _zoom = target);
  }

  Widget _page(int idx, String raw) {
    final tc = _tcs.putIfAbsent(idx, () => TransformationController());
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTapDown: (d) => _doubleTapPos[idx] = d.localPosition,
      onDoubleTap: () => _doubleTap(idx),
      child: InteractiveViewer(
        transformationController: tc,
        // v4.3: 允许捏合到 0.8x（松手回弹 1x）；放大后单指平移始终可用（1x 时边界自然锁住不动）
        minScale: 0.8,
        maxScale: 4,
        panEnabled: true,
        scaleEnabled: true,
        onInteractionStart: (_) => _cancelBounce(),
        onInteractionUpdate: (details) {
          final next = tc.value.getMaxScaleOnAxis();
          if (next.isFinite && (next - _zoom).abs() > .01) {
            setState(() => _zoom = next);
          }
        },
        onInteractionEnd: (_) {
          final raw = tc.value.getMaxScaleOnAxis();
          if (!raw.isFinite) return;
          if (raw < 0.995) {
            // 捏小到 1x 以下 → 回弹到 1x
            _cancelBounce();
            _resetZoom(idx, animate: true);
            return;
          }
          final next = raw.clamp(1.0, 4.0);
          if ((next - _zoom).abs() > .01) setState(() => _zoom = next);
        },
        child: Center(
          child: PrivacyBlur(
            sigma: 22,
            child: _ProgressiveImage(
              key: ValueKey('img-${idx}-${_origAttempt[idx] ?? 0}'),
              raw: raw,
              loadOriginal: _origRequested.contains(idx),
              onRetryOriginal: () => _loadOriginal(force: true),
              onOriginalState: (ok) {
                if (!mounted) return;
                setState(() {
                  if (ok) {
                    _origReadyIds.add(idx);
                    _origFailedIds.remove(idx);
                    RouteImage.broadcastHeal();
                  } else {
                    _origReadyIds.remove(idx);
                    _origFailedIds.add(idx);
                  }
                });
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _glassButton(IconData icon, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(color: const Color(0x55000000), shape: BoxShape.circle, border: Border.all(color: const Color(0x22FFFFFF))),
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }

  Widget _glassTextButton(String text, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: const Color(0x55000000), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0x22FFFFFF))),
        child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
      ),
    );
  }
}


/// 先显示小图；只有点「原图」才加载原图成功后再替换。
class _ProgressiveImage extends StatefulWidget {
  final String raw;
  final bool loadOriginal;
  final VoidCallback? onRetryOriginal;
  final ValueChanged<bool>? onOriginalState;
  const _ProgressiveImage({
    super.key,
    required this.raw,
    this.loadOriginal = false,
    this.onRetryOriginal,
    this.onOriginalState,
  });

  @override
  State<_ProgressiveImage> createState() => _ProgressiveImageState();
}

class _ProgressiveImageState extends State<_ProgressiveImage> {
  bool _origReady = false;
  bool _origFailed = false;
  bool _thumbFailed = false;
  bool _loading = false;
  bool _thumbLoaded = false;
  int _thumbNonce = 0;
  int _origNonce = 0;
  late String _thumb;
  late String _orig;

  bool get _same => _thumb == _orig;

  @override
  void initState() {
    super.initState();
    _thumb = MediaHubApi.proxyImageUrl(MediaHubApi.thumbUrl(widget.raw, w: 400));
    _orig = MediaHubApi.proxyImageUrl(MediaHubApi.imageUrl(widget.raw));
    ImageViewerPage.debugOnRequest?.call('thumb', _thumb);
    if (widget.loadOriginal && !_same) _loadOrig();
  }

  @override
  void didUpdateWidget(covariant _ProgressiveImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.loadOriginal && !oldWidget.loadOriginal && !_same) _loadOrig();
  }

  int _reqGen = 0;

  Future<void> _loadOrig() async {
    if (_origReady || _loading) return;
    final gen = ++_reqGen;
    var failed = false;
    ImageViewerPage.debugOnRequest?.call('orig', _orig);
    await NetworkImage(_orig).evict();
    if (!mounted) return;
    setState(() { _loading = true; _origFailed = false; });
    try {
      await precacheImage(
        NetworkImage(_orig),
        context,
        onError: (_, __) {
          failed = true;
        },
      );
      if (!mounted || gen != _reqGen) return;
      if (failed) {
        setState(() { _origFailed = true; _origReady = false; _loading = false; });
        _notifyOriginal(false);
        return;
      }
      setState(() { _origReady = true; _loading = false; _origFailed = false; });
      _notifyOriginal(true);
    } catch (_) {
      if (!mounted || gen != _reqGen) return;
      setState(() { _origFailed = true; _origReady = false; _loading = false; });
      _notifyOriginal(false);
    }
  }

  /// 回调父级放到帧后，避免图片加载立即失败时在 build 阶段触发父级 setState。
  void _notifyOriginal(bool ok) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onOriginalState?.call(ok);
    });
  }

  void _onThumbLoaded() {
    if (_thumbLoaded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _thumbLoaded) return;
      _thumbLoaded = true;
      if (_same) {
        _origReady = true;
        _origFailed = false;
      }
      if (mounted) setState(() {});
      if (_same) _notifyOriginal(true);
    });
  }

  void _onThumbError() {
    if (_thumbFailed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _thumbFailed) return;
      setState(() {
        _thumbFailed = true;
        _thumbLoaded = false;
        if (_same) {
          _origReady = false;
          _origFailed = true;
        }
      });
      if (_same) _notifyOriginal(false);
    });
  }

  Future<void> _retryThumb() async {
    await NetworkImage(_thumb).evict();
    if (!mounted) return;
    setState(() {
      _thumbFailed = false;
      _thumbLoaded = false;
      _thumbNonce++;
      if (_same) {
        _origReady = false;
        _origFailed = false;
      }
    });
  }

  Widget _thumbError() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.broken_image_outlined, color: Colors.white38, size: 40),
          const SizedBox(height: 10),
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('viewer-img-retry'),
              customBorder: const CircleBorder(),
              onTap: () {
                if (_same && widget.onRetryOriginal != null) {
                  widget.onRetryOriginal!();
                } else {
                  _retryThumb();
                }
              },
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0x55000000),
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0x33FFFFFF)),
                ),
                child: const Icon(Icons.refresh_rounded, color: Colors.white, size: 22),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_thumbFailed)
          _thumbError()
        else
          Image.network(
            _thumb,
            key: ValueKey('viewer-thumb-$_thumbNonce'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            frameBuilder: (ctx, child, frame, wasSync) {
              if (frame != null || wasSync) _onThumbLoaded();
              return child;
            },
            loadingBuilder: (ctx, child, progress) {
              if (progress == null) return child;
              return const Center(
                child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xB3FFFFFF))),
              );
            },
            errorBuilder: (_, __, ___) {
              _onThumbError();
              return const SizedBox.shrink();
            },
          ),
        if (!_same && _origReady)
          Image.network(
            _orig,
            key: ValueKey('viewer-orig-$_origNonce'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                setState(() { _origReady = false; _origFailed = true; });
                _notifyOriginal(false);
              });
              return const SizedBox.shrink();
            },
          ),
        if (_loading)
          Positioned(
            bottom: 76,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: const Color(0x88000000), borderRadius: BorderRadius.circular(999)),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.white70)),
                    SizedBox(width: 6),
                    Text('原图加载中…', style: TextStyle(color: Colors.white70, fontSize: 10)),
                  ],
                ),
              ),
            ),
          ),
        if (_origFailed && !_same)
          Positioned(
            bottom: 76,
            left: 0,
            right: 0,
            child: Center(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey('viewer-orig-retry'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    if (widget.onRetryOriginal != null) {
                      _origReady = false;
                      _origFailed = false;
                      widget.onRetryOriginal!();
                    } else {
                      _loadOrig();
                    }
                  },
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: const Color(0x66000000),
                      shape: BoxShape.circle,
                      border: Border.all(color: const Color(0x33FFFFFF)),
                    ),
                    child: const Icon(Icons.refresh_rounded, color: Colors.white, size: 18),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
