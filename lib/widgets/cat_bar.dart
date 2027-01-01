import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// 分类条统一胶囊项：选中 brand 底白字，未选中白底 text2；高度约 44（含触控区）。
class CatBarItem {
  final String key;
  final String label;
  final bool selected;

  const CatBarItem(this.key, this.label, {this.selected = false});
}

/// 顶部一级分类 / 二级分类 / 本地目录共用的横向分类条：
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

  Widget _chip(CatBarItem item) {
    final on = item.selected;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        key: keyPrefix.isEmpty ? null : ValueKey('$keyPrefix-${item.key}'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => onSelect(item.key),
        child: Container(
          height: 34,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: on ? AppColors.brand : Colors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: on ? AppColors.brand : AppColors.border),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 160),
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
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
        key: const ValueKey('cat-filter-btn'),
        borderRadius: BorderRadius.circular(999),
        onTap: onFilter,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(Icons.tune_rounded, size: 20, color: selectedCount > 0 ? AppColors.brand : AppColors.text2),
              if (selectedCount > 0)
                Positioned(
                  right: 5,
                  top: 5,
                  child: Container(
                    key: const ValueKey('cat-filter-badge'),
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
      padding: const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        height: 44,
        child: Row(
          children: [
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
                children: [
                  for (final it in items) _chip(it),
                  if (onClear != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: InkWell(
                        key: const ValueKey('cat-clear'),
                        borderRadius: BorderRadius.circular(999),
                        onTap: onClear,
                        child: Container(
                          height: 34,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: AppColors.surface2,
                            borderRadius: BorderRadius.circular(999),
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
