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
class TopTabBar extends StatelessWidget {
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

  Widget _chip(TopTabItem item) {
    final on = item.selected;
    return Padding(
      padding: const EdgeInsets.only(right: chipRightGap),
      child: InkWell(
        key: keyPrefix.isEmpty ? null : ValueKey('$keyPrefix-${item.key}'),
        borderRadius: BorderRadius.circular(chipRadius),
        onTap: () => onSelect(item.key),
        child: Container(
          height: chipHeight,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: on ? AppColors.brand : Colors.white,
            borderRadius: BorderRadius.circular(chipRadius),
            border: Border.all(color: on ? AppColors.brand : AppColors.border),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: chipFontSize,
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
        key: filterKey ?? const ValueKey('cat-filter-btn'),
        borderRadius: BorderRadius.circular(chipRadius),
        onTap: onFilter,
        child: SizedBox(
          width: filterSize,
          height: filterSize,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(Icons.tune_rounded, size: 20, color: selectedCount > 0 ? AppColors.brand : AppColors.text2),
              if (selectedCount > 0)
                Positioned(
                  right: 5,
                  top: 5,
                  child: Container(
                    key: filterBadgeKey ?? const ValueKey('cat-filter-badge'),
                    constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: AppColors.brand, shape: BoxShape.circle),
                    child: Text(
                      selectedCount > 99 ? '99' : '$selectedCount',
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
    return Padding(
      padding: const EdgeInsets.only(bottom: bottomGap),
      child: SizedBox(
        height: barHeight,
        child: Row(
          children: [
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: listPadding,
                children: [
                  for (final it in items) _chip(it),
                  if (onClear != null)
                    Padding(
                      padding: const EdgeInsets.only(right: chipRightGap),
                      child: InkWell(
                        key: const ValueKey('cat-clear'),
                        borderRadius: BorderRadius.circular(chipRadius),
                        onTap: onClear,
                        child: Container(
                          height: chipHeight,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: AppColors.surface2,
                            borderRadius: BorderRadius.circular(chipRadius),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Text(clearLabel, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text2)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (onFilter != null) _filterButton(),
          ],
        ),
      ),
    );
  }
}
