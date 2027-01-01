import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/tokens.dart';

/// 分类/目录条目识别（v5.1）：只看 id 是否以 t:（标签）或 a:（演员/模特）开头，
/// 不看 cover/sub；覆盖所有走 MediaCard 的列表入口。
bool isDirItem(MediaItem item) => RegExp(r'^[at]:').hasMatch(item.id);

/// 目录条目卡片：文字分类卡（标题大字 + 数量/说明小字，淡色底 + 描边，不用封面）。
class DirectoryCard extends StatelessWidget {
  final String title;
  final String desc;
  final VoidCallback? onTap;

  const DirectoryCard({super.key, required this.title, this.desc = '', this.onTap});

  @override
  Widget build(BuildContext context) {
    final sub = desc.trim();
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          decoration: BoxDecoration(
            color: AppColors.brand50,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.brand.withValues(alpha: .22)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.text),
              ),
              const Spacer(),
              Row(
                children: [
                  Icon(sub.isNotEmpty ? Icons.folder_rounded : Icons.chevron_right_rounded,
                      size: 14, color: AppColors.brand),
                  const SizedBox(width: 3),
                  Expanded(
                    child: Text(
                      sub.isEmpty ? '分类' : sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: AppColors.text2, fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
