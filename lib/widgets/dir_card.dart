import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/tokens.dart';
import 'route_image.dart';

/// 分类/目录条目识别（v5.1）：只看 id 是否以 t:（标签）或 a:（演员/模特）开头，
/// 不看 cover/sub；覆盖所有走 MediaCard 的列表入口。
bool isDirItem(MediaItem item) => RegExp(r'^[at]:').hasMatch(item.id);

/// 目录条目卡片：有封面时铺满圆角封面 + 渐变遮罩 + 名称（cos 模特/标签）；
/// 无封面保持文字分类卡（标题大字 + 数量/说明小字，淡色底 + 描边）。
class DirectoryCard extends StatelessWidget {
  final String title;
  final String desc;
  final String cover;
  final String src;
  final VoidCallback? onTap;

  const DirectoryCard({
    super.key,
    required this.title,
    this.desc = '',
    this.cover = '',
    this.src = '',
    this.onTap,
  });

  Widget _fallback() {
    final sub = desc.trim();
    return Container(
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
    );
  }

  Widget _withCover() {
    final sub = desc.trim();
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Stack(
        fit: StackFit.expand,
        children: [
          RouteImage(
            src: src,
            url: cover,
            fit: BoxFit.cover,
            errorWidget: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF2A4A44), Color(0xFF0E1F1C)],
                ),
              ),
            ),
          ),
          // 底部渐变遮罩，保证浅色封面上标题也清晰
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0xCC000000)],
                stops: [0.42, 1],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 9),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                        color: Colors.white,
                        shadows: [Shadow(color: Color(0x99000000), blurRadius: 6)],
                      ),
                    ),
                  ),
                ),
                if (sub.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: Colors.white70, fontWeight: FontWeight.w500),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: cover.trim().isEmpty ? _fallback() : _withCover(),
      ),
    );
  }
}
