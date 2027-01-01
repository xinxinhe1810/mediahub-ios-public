import 'package:flutter/material.dart';

import 'top_tab_bar.dart';

/// 分类条统一胶囊项：选中 brand 底白字，未选中白底 text2；高度约 44（含触控区）。
class CatBarItem {
  final String key;
  final String label;
  final bool selected;

  const CatBarItem(this.key, this.label, {this.selected = false});
}

/// 顶部一级分类 / 二级分类 / 本地目录共用的横向分类条（样式与 TopTabBar 一致）：
/// - 无「二级分类」文字标签；
/// - 横向滚动并保留左右 padding 露出相邻分类；
/// - 右侧可选筛选按钮仅保留 tune 图标（44x44，已选时角标显示数字）；
/// - 整条下方与内容区间距 10px。
class CatBar extends StatelessWidget {
  final List<CatBarItem> items;
  final ValueChanged<String> onSelect;
  final String keyPrefix;
  final int selectedCount;
  final VoidCallback? onFilter;
  final VoidCallback? onClear;
  final String clearLabel;

  const CatBar({
    super.key,
    required this.items,
    required this.onSelect,
    this.keyPrefix = '',
    this.selectedCount = 0,
    this.onFilter,
    this.onClear,
    this.clearLabel = '清空 ✕',
  });

  @override
  Widget build(BuildContext context) {
    return TopTabBar(
      items: [
        for (final it in items) TopTabItem(it.key, it.label, selected: it.selected),
      ],
      onSelect: onSelect,
      keyPrefix: keyPrefix,
      selectedCount: selectedCount,
      onFilter: onFilter,
      onClear: onClear,
      clearLabel: clearLabel,
    );
  }
}
