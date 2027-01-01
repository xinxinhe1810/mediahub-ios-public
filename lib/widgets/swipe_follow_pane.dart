import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 左右跟手拖动容器（v4.9）：内容随手指位移；松手超过阈值/轻扫切换相邻 tab，
/// 不足则动画回弹。顶部/底部 tab 选中态由外层在 onSwipe 时同步。
class SwipeFollowPane extends StatefulWidget {
  final Widget child;

  /// 松手切换方向：-1 上一个 / +1 下一个；为空时只跟手位移 + 回弹。
  final ValueChanged<int>? onSwipe;
  final bool canSwipePrev;
  final bool canSwipeNext;
  /// false 时完全禁用横向拖动（推荐流/列表等非顶部一级分类页避免与竖滑 feed 冲突）。
  final bool enabled;

  /// 松手切换阈值（占宽度比例）。
  final double thresholdFraction;

  /// 轻扫速度阈值（px/s），超过直接切换。
  final double flingVelocity;
  final Duration settleDuration;

  const SwipeFollowPane({
    super.key,
    required this.child,
    this.onSwipe,
    this.canSwipePrev = true,
    this.canSwipeNext = true,
    this.enabled = true,
    this.thresholdFraction = .22,
    this.flingVelocity = 320,
    this.settleDuration = const Duration(milliseconds: 180),
  });

  @override
  State<SwipeFollowPane> createState() => _SwipeFollowPaneState();
}

class _SwipeFollowPaneState extends State<SwipeFollowPane> with SingleTickerProviderStateMixin {
  late final AnimationController _settle =
      AnimationController(vsync: this, duration: widget.settleDuration);
  double _dx = 0;
  double _settleFrom = 0;
  double _width = 0;

  @override
  void initState() {
    super.initState();
    _settle.addListener(() {
      if (!mounted) return;
      setState(() => _dx = _settleFrom * (1 - _settle.value));
    });
  }

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  /// 没有相邻 tab 的方向加阻尼，避免拖出空白。
  double _resist(double raw) {
    final atEdge = (raw > 0 && !widget.canSwipePrev) || (raw < 0 && !widget.canSwipeNext);
    return atEdge ? raw * .25 : raw;
  }

  void _onStart(DragStartDetails _) {
    _settle.stop();
    _width = context.size?.width ?? 0;
  }

  void _onUpdate(DragUpdateDetails d) {
    if (_width <= 0) return;
    final next = _resist(_dx + d.delta.dx);
    setState(() => _dx = next.clamp(-_width, _width));
  }

  void _onEnd(DragEndDetails d) {
    if (_width <= 0) return;
    final v = d.primaryVelocity ?? 0;
    int dir = 0;
    if (v.abs() > widget.flingVelocity) {
      dir = v < 0 ? 1 : -1;
    } else if (_dx.abs() >= _width * widget.thresholdFraction) {
      dir = _dx < 0 ? 1 : -1;
    }
    if (dir == 1 && !widget.canSwipeNext) dir = 0;
    if (dir == -1 && !widget.canSwipePrev) dir = 0;
    if (dir != 0 && widget.onSwipe != null) {
      _settle.stop();
      _dx = 0;
      widget.onSwipe!(dir);
      if (mounted) setState(() {});
      return;
    }
    _settleBack();
  }

  void _settleBack() {
    if (_dx == 0) return;
    _settleFrom = _dx;
    _settle.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // down：越过 slop 立即把累计位移交给内容，消除跟手死区
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: _onStart,
      onHorizontalDragUpdate: _onUpdate,
      onHorizontalDragEnd: _onEnd,
      onHorizontalDragCancel: _settleBack,
      child: ClipRect(
        child: Transform.translate(
          key: const ValueKey('swipe-follow-content'),
          offset: Offset(_dx, 0),
          child: widget.child,
        ),
      ),
    );
  }
}
