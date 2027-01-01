import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../services/ui_layout.dart';
import '../state/privacy.dart';
import '../theme/tokens.dart';
import '../screens/kind_items_page.dart';
import 'dir_card.dart';
import 'route_image.dart';

class BadgePill extends StatelessWidget {
  final String text;
  const BadgePill(this.text, {super.key});

  Color _bg() {
    switch (text) {
      case '已入库':
      case '可播放':
        return AppColors.brand.withValues(alpha: .92);
      case '下载中':
      case '洗版中':
        return AppColors.accent;
      case '追更中':
        return AppColors.info;
      case '可洗版':
      case '已洗版':
        return Colors.white.withValues(alpha: .88);
      case '无码':
        return AppColors.success;
      case '离线':
      case '已下架':
        return AppColors.danger;
      default:
        return const Color(0x99000000);
    }
  }

  Color _fg() {
    if (text == '可洗版' || text == '已洗版') return AppColors.brand600;
    if (text == '下载中' || text == '洗版中') return const Color(0xFF2B1B06);
    return Colors.white;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: _bg(),
        borderRadius: BorderRadius.circular(5),
        border: (text == '可洗版' || text == '已洗版')
            ? Border.all(color: AppColors.brand.withValues(alpha: .25))
            : null,
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          height: 1,
          color: _fg(),
        ),
      ),
    );
  }
}

class MediaCountTags extends StatelessWidget {
  final List<String> labels;
  final Alignment alignment;
  const MediaCountTags({super.key, required this.labels, this.alignment = Alignment.topRight});

  @override
  Widget build(BuildContext context) {
    if (labels.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: alignment,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final l in labels)
              Container(
                margin: const EdgeInsets.only(bottom: 3),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(4)),
                child: Text(l, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700, height: 1.1)),
              ),
          ],
        ),
      ),
    );
  }
}

/// 是否图文源（ratio=image 或条目 type=gallery/image）。
bool isImageTextCard(MediaItem item, String src) {
  final key = canonicalSrc(src.isNotEmpty ? src : item.src);
  final def = findSource(key);
  if (def != null && def.ratio == 'image') return true;
  final t = item.type.trim().toLowerCase();
  return t == 'gallery' || t == 'image';
}

/// 图文源卡片数量小 tag：`N图` / `M视频`，为 0 或缺失不显示；视频源不显示。
List<String> imageTextTagLabels(MediaItem item, String src) {
  if (!isImageTextCard(item, src)) return const [];
  return [
    if (item.imgs > 0) '${item.imgs}图',
    if (item.videos > 0) '${item.videos}视频',
  ];
}

class MediaCard extends StatelessWidget {
  final MediaItem item;
  final String src;
  final bool videoRatio;
  final VoidCallback? onTap;

  const MediaCard({
    super.key,
    required this.item,
    required this.src,
    required this.videoRatio,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // v5.1: 目录条目（id t:/a:）渲染为文字分类卡，不使用封面，点击进入该源分类列表。
    if (isDirItem(item)) {
      return DirectoryCard(
        key: ValueKey('dir-card-${item.id}'),
        title: item.title,
        desc: item.desc,
        onTap: () => openDirectoryEntry(context, src.isNotEmpty ? src : item.src, item),
      );
    }
    final img = MediaHubApi.coverUrl(src.isNotEmpty ? src : item.src, item);
    final badges = item.badges;
    final countTags = imageTextTagLabels(item, src);
    final card = _buildCard(img, badges, countTags);
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) => priv
          ? ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12), child: card)
          : card,
    );
  }

  Widget _buildCard(String img, List<String> badges, [List<String> countTags = const []]) {
    final layout = UiLayout.current;
    final cornerText = item.eps > 1
        ? item.corner
        : (layout.showDuration ? item.corner : '');
    final metaParts = <String>[
      if (layout.showAuthor && item.author.isNotEmpty) item.author,
      if (layout.showScore && item.score.isNotEmpty) '热度 ${item.score}',
    ];
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: videoRatio ? 16 / 9 : 3 / 4,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(color: const Color(0xFFE3EBE8)),
                  if (img.isNotEmpty)
                    RouteImage(
                      src: src,
                      url: img,
                      fit: BoxFit.cover,
                      errorWidget: const Center(
                        child: Icon(Icons.image_not_supported_outlined, color: AppColors.text3),
                      ),
                    ),
                  if (countTags.isNotEmpty)
                    Positioned.fill(child: MediaCountTags(labels: countTags)),
                  if (badges.isNotEmpty)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final b in badges.take(2)) ...[
                            BadgePill(b),
                            const SizedBox(width: 4),
                          ],
                        ],
                      ),
                    ),
                  Positioned(
                    left: 6,
                    bottom: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(color: const Color(0xA6000000), borderRadius: BorderRadius.circular(5)),
                      child: Text(sourceLabel(src), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                    ),
                  ),
                  if (cornerText.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xA6000000),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          cornerText,
                          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.35),
          ),
          if (metaParts.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              metaParts.join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppColors.text3),
            ),
          ],
        ],
      ),
    );
  }
}

String sourceLabel(String src) {
  switch (src) {
    case 'av321':
      return '321AV · 影视';
    case 'av591':
      return '591AV · 影视';
    case 'chengguo':
      return '橙果短剧';
    case 'duanju55':
      return '五五短剧';
    case 'dsd':
      return '懂色帝';
    default:
      return src;
  }
}
