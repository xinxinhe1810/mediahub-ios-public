import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// 顶部 tab / 来源条统一项：选中态由外部状态决定。
class TopTabItem {
  final String key;
  final String label;
  final bool selected;

  const TopTabItem(this.key, this.label, {this.selected = false});
}

/// 顶部 tab / 来源条统一组件（v5.12）：单源顶部一级 tab、全站聚合页来源条、
/// 二级分类 / 本地目录条共用同一套样式参数（左右 padding、下方空隙、
/// chips 高度/字号/圆角/选中态），避免多处手写 padding 漂移。
///
/// - 高度 44，左右 padding 16，chip 高度 34，字号 12，胶囊圆角 999；
/// - 选中态 brand 底白字 w700，未选中白底 text2 w600；
/// - 右侧可选筛选按钮 44x44（仅 tune 图标，已选时显示数量角标）。
/// - v5.16: 选中项变化/首次布局后自动把选中 chip 滚动到视口中间；
///   位置用文本宽度估算，不依赖 offscreen 未构建 child 的 GlobalKey。
class TopTabBar extends StatefulWidget {
  final List<TopTabItem> items;
  final ValueChanged<String> onSelect;
  final String keyPrefix;
  final int selectedCount;
  final VoidCallback? onFilter;
  final Key? filterKey;
  final Key? filterBadgeKey;
  final VoidCallback? onClear;
  final String clearLabel;

  /// 统一样式参数（测试断言全站/单源一致）。
  static const double barHeight = 44;
  static const double chipHeight = 34;
  static const double chipRadius = 999;
  static const double chipFontSize = 12;
  static const double chipRightGap = 8;
  static const EdgeInsets listPadding = EdgeInsets.fromLTRB(16, 5, 16, 5);
  static const double bottomGap = 10;
  static const double filterSize = 44;

  const TopTabBar({
    super.key,
    required this.items,
    required this.onSelect,
    this.keyPrefix = '',
    this.selectedCount = 0,
    this.onFilter,
    this.filterKey,
    this.filterBadgeKey,
    this.onClear,
    this.clearLabel = '清空 ✕',
  });

  @override
  State<TopTabBar> createState() => _TopTabBarState();
}

class _TopTabBarState extends State<TopTabBar> {
  final ScrollController _scroll = ScrollController();
  double _viewportWidth = 0;
  String _lastSignature = '';
  bool _centeredOnce = false;
  bool _syncScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleCenter();
  }

  @override
  void didUpdateWidget(covariant TopTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sig = _signature(widget.items);
    if (sig != _lastSignature) _scheduleCenter();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  String _signature(List<TopTabItem> items) {
    final b = StringBuffer();
    for (final it in items) {
      b.write(it.key);
      b.write('=');
      b.write(it.label);
      b.write(it.selected ? ':1|' : ':0|');
    }
    b.write('clear:${widget.onClear != null}');
    return b.toString();
  }

  void _scheduleCenter() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      _centerSelected();
    });
  }

  double _chipWidth(TopTabItem item, TextScaler scaler, TextStyle baseStyle) {
    final tp = TextPainter(
      text: TextSpan(
        text: item.label,
        style: baseStyle.merge(TextStyle(
          fontSize: TopTabBar.chipFontSize,
          fontWeight: item.selected ? FontWeight.w700 : FontWeight.w600,
        )),
      ),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final tw = math.min(tp.width, 160.0);
    // Container 左右 padding 14*2 + Border.all(1)*2；ConstrainedBox 限宽 160。
    return tw + 28 + 2;
  }

  void _centerSelected() {
    if (!mounted || !_scroll.hasClients || _viewportWidth <= 0) return;
    final items = widget.items;
    final idx = items.indexWhere((e) => e.selected);
    if (idx < 0) return;
    final scaler = MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final baseStyle = DefaultTextStyle.of(context).style;
    double x = TopTabBar.listPadding.left;
    double center = x;
    for (var i = 0; i < items.length; i++) {
      final w = _chipWidth(items[i], scaler, baseStyle);
      if (i == idx) {
        center = x + w / 2;
        break;
      }
      x += w + TopTabBar.chipRightGap;
    }
    final pos = _scroll.position;
    final target = (center - _viewportWidth / 2).clamp(0.0, pos.maxScrollExtent);
    if (!_centeredOnce) {
      _centeredOnce = true;
      if ((pos.pixels - target).abs() > 0.5) _scroll.jumpTo(target);
      return;
    }
    if ((pos.pixels - target).abs() <= 1.0) return;
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _chip(TopTabItem item) {
    final on = item.selected;
    return Padding(
      padding: const EdgeInsets.only(right: TopTabBar.chipRightGap),
      child: InkWell(
        key: widget.keyPrefix.isEmpty ? null : ValueKey('${widget.keyPrefix}-${item.key}'),
        borderRadius: BorderRadius.circular(TopTabBar.chipRadius),
        onTap: () => widget.onSelect(item.key),
        child: Container(
          height: TopTabBar.chipHeight,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: on ? AppColors.brand : Colors.white,
            borderRadius: BorderRadius.circular(TopTabBar.chipRadius),
            border: Border.all(color: on ? AppColors.brand : AppColors.border),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: TopTabBar.chipFontSize,
                fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                color: on ? Colors.white : AppColors.text2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterButton() {
    return Padding(
      padding: const EdgeInsets.only(left: 4, right: 6),
      child: InkWell(
        key: widget.filterKey ?? const ValueKey('cat-filter-btn'),
        borderRadius: BorderRadius.circular(TopTabBar.chipRadius),
        onTap: widget.onFilter,
        child: SizedBox(
          width: TopTabBar.filterSize,
          height: TopTabBar.filterSize,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(Icons.tune_rounded, size: 20, color: widget.selectedCount > 0 ? AppColors.brand : AppColors.text2),
              if (widget.selectedCount > 0)
                Positioned(
                  right: 5,
                  top: 5,
                  child: Container(
                    key: widget.filterBadgeKey ?? const ValueKey('cat-filter-badge'),
                    constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: AppColors.brand, shape: BoxShape.circle),
                    child: Text(
                      widget.selectedCount > 99 ? '99' : '${widget.selectedCount}',
                      style: const TextStyle(fontSize: 9, height: 1.1, fontWeight: FontWeight.w700, color: Colors.white),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sig = _signature(widget.items);
    if (sig != _lastSignature) {
      _lastSignature = sig;
      _scheduleCenter();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: TopTabBar.bottomGap),
      child: SizedBox(
        height: TopTabBar.barHeight,
        child: Row(
          children: [
            Expanded(
              child: LayoutBuilder(builder: (context, constraints) {
                if (constraints.maxWidth != _viewportWidth) {
                  _viewportWidth = constraints.maxWidth;
                  _scheduleCenter();
                }
                return ListView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: TopTabBar.listPadding,
                  children: [
                    for (final it in widget.items) _chip(it),
                    if (widget.onClear != null)
                      Padding(
                        padding: const EdgeInsets.only(right: TopTabBar.chipRightGap),
                        child: InkWell(
                          key: const ValueKey('cat-clear'),
                          borderRadius: BorderRadius.circular(TopTabBar.chipRadius),
                          onTap: widget.onClear,
                          child: Container(
                            height: TopTabBar.chipHeight,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: AppColors.surface2,
                              borderRadius: BorderRadius.circular(TopTabBar.chipRadius),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: Text(widget.clearLabel, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text2)),
                          ),
                        ),
                      ),
                  ],
                );
              }),
            ),
            if (widget.onFilter != null) _filterButton(),
          ],
        ),
      ),
    );
  }
}
