import 'package:flutter/material.dart';

import '../services/source_cats.dart';
import '../theme/tokens.dart';

/// 列表页二级分类条（v4.3）：顶部可见已选状态，可多选/单选，支持清空；
/// 点「筛选」打开底部面板全量勾选。
class SourceCatBar extends StatelessWidget {
  final List<SourceCat> cats;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  const SourceCatBar({super.key, required this.cats, required this.selected, required this.onChanged});

  void _toggle(Set<String> base, String name, ValueChanged<Set<String>> emit) {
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
                              if (!temp.add(c.name)) temp.remove(c.name);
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
                    child: Text(temp.isEmpty ? '不筛选（全部）' : '应用筛选（已选 ${temp.length}）', style: const TextStyle(fontWeight: FontWeight.w600)),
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
    return SizedBox(
      height: 38,
      child: Row(
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 16, right: 6),
            child: Text('二级分类', style: TextStyle(fontSize: 10, color: AppColors.text3, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final c in cats)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: InkWell(
                      key: ValueKey('cat-chip-${c.name}'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => _toggle(selected, c.name, onChanged),
                      child: Container(
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: selected.contains(c.name) ? AppColors.brand : Colors.white,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: selected.contains(c.name) ? AppColors.brand : AppColors.border),
                        ),
                        child: Text(
                          selected.contains(c.name) ? '${c.name} ✓' : c.name,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: selected.contains(c.name) ? Colors.white : AppColors.text2,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (selected.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: InkWell(
                      key: const ValueKey('cat-clear'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => onChanged(<String>{}),
                      child: Container(
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppColors.surface2,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: const Text('清空 ✕', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text2)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          InkWell(
            key: const ValueKey('cat-filter-btn'),
            onTap: () => _openFilterSheet(context),
            borderRadius: BorderRadius.circular(999),
            child: Container(
              margin: const EdgeInsets.only(left: 6, right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              decoration: BoxDecoration(
                color: selected.isEmpty ? AppColors.surface2 : AppColors.brand50,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: selected.isEmpty ? AppColors.border : AppColors.brand),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.tune_rounded, size: 14, color: selected.isEmpty ? AppColors.text2 : AppColors.brand),
                  const SizedBox(width: 4),
                  Text(
                    selected.isEmpty ? '筛选' : '已选 ${selected.length}',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: selected.isEmpty ? AppColors.text2 : AppColors.brand),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
