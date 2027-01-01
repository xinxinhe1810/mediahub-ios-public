import 'package:flutter/material.dart';

import '../services/source_cats.dart';
import '../theme/tokens.dart';
import 'cat_bar.dart';

/// 列表页二级分类条（v5.1）：与顶部一级分类条共用 CatBar 胶囊样式；
/// 不再显示「二级分类」文字，右侧筛选按钮仅 tune 图标 + 已选角标。
class SourceCatBar extends StatelessWidget {
  final List<SourceCat> cats;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  /// v5.6: 单选语义（tx 等 catQuery 只带一个 id 的源）：点新项替换旧项，再点已选项取消回全部。
  final bool singleSelect;

  const SourceCatBar({
    super.key,
    required this.cats,
    required this.selected,
    required this.onChanged,
    this.singleSelect = false,
  });

  void _toggle(Set<String> base, String name, ValueChanged<Set<String>> emit) {
    if (singleSelect) {
      if (base.contains(name)) {
        emit(<String>{});
      } else {
        emit(<String>{name});
      }
      return;
    }
    final next = Set<String>.from(base);
    if (!next.add(name)) next.remove(name);
    emit(next);
  }

  Future<void> _openFilterSheet(BuildContext context) async {
    var temp = Set<String>.from(selected);
    final result = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('二级分类筛选', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setSheet(() => temp.clear()),
                      child: const Text('清空', style: TextStyle(fontSize: 12)),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('关闭', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .52),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final c in cats)
                          InkWell(
                            key: ValueKey('cat-option-${c.name}'),
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => setSheet(() {
                              if (singleSelect) {
                                if (temp.contains(c.name)) {
                                  temp = <String>{};
                                } else {
                                  temp = <String>{c.name};
                                }
                              } else if (!temp.add(c.name)) {
                                temp.remove(c.name);
                              }
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                              decoration: BoxDecoration(
                                color: temp.contains(c.name) ? AppColors.brand : Colors.white,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: temp.contains(c.name) ? AppColors.brand : AppColors.border),
                              ),
                              child: Text(
                                c.count != null ? '${c.name} ${c.count}' : c.name,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: temp.contains(c.name) ? Colors.white : AppColors.text2,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    key: const ValueKey('cat-filter-apply'),
                    onPressed: () => Navigator.pop(ctx, temp),
                    style: FilledButton.styleFrom(backgroundColor: AppColors.brand, minimumSize: const Size.fromHeight(44)),
                    child: Text(
                      temp.isEmpty
                          ? '不筛选（全部）'
                          : singleSelect
                              ? '应用筛选（已选 1）'
                              : '应用筛选（已选 ${temp.length}）',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (result != null) onChanged(result);
  }

  @override
  Widget build(BuildContext context) {
    if (cats.isEmpty) return const SizedBox.shrink();
    return CatBar(
      keyPrefix: 'cat-chip',
      items: [
        for (final c in cats) CatBarItem(c.name, c.name, selected: selected.contains(c.name)),
      ],
      onSelect: (name) => _toggle(selected, name, onChanged),
      selectedCount: selected.length,
      onFilter: () => _openFilterSheet(context),
      onClear: selected.isEmpty ? null : () => onChanged(<String>{}),
    );
  }
}
