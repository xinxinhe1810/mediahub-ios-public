import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Badge;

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
  /// 服务端 tone：brand|accent|info|danger|success|gold|dark|white；为空时回退按文案配色。
  final String? tone;
  const BadgePill(this.text, {super.key, this.tone});

  static const _tones = {'brand', 'accent', 'info', 'danger', 'success', 'gold', 'dark', 'white'};

  String _toneName() {
    final t = (tone ?? '').trim().toLowerCase();
    if (_tones.contains(t)) return t;
    switch (text) {
      case '已入库':
      case '可播放':
        return 'brand';
      case '下载中':
      case '洗版中':
        return 'accent';
      case '追更中':
        return 'info';
      case '可洗版':
      case '已洗版':
        return 'white';
      case '无码':
        return 'success';
      case '离线':
      case '已下架':
        return 'danger';
      default:
        return 'dark';
    }
  }

  Color _bg(String t) {
    switch (t) {
      case 'brand':
        return AppColors.brand.withValues(alpha: .92);
      case 'accent':
        return AppColors.accent;
      case 'info':
        return AppColors.info;
      case 'danger':
        return AppColors.danger;
      case 'success':
        return AppColors.success;
      case 'gold':
        return const Color(0xFFD9A441);
      case 'white':
        return Colors.white.withValues(alpha: .88);
      case 'dark':
      default:
        return const Color(0xA6000000);
    }
  }

  Color _fg(String t) {
    switch (t) {
      case 'white':
        return AppColors.brand600;
      case 'accent':
      case 'gold':
        return const Color(0xFF2B1B06);
      default:
        return Colors.white;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _toneName();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: _bg(t),
        borderRadius: BorderRadius.circular(5),
        border: t == 'white' ? Border.all(color: AppColors.brand.withValues(alpha: .25)) : null,
      ),
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          height: 1,
          color: _fg(t),
        ),
      ),
    );
  }
}

/// 从服务端 badges 中选出卡片上展示的角标：按 priority 降序，整体最多 3 个。
List<Badge> pickCardBadges(List<Badge> raw, {int max = 3}) {
  final sorted = sortBadgesByPriority(raw);
  return sorted.take(max).toList();
}

/// 服务端 badges 三槽位：tl 左上、bl 左下、br 右下。
/// - tl（v5.16）同槽多个横向从左到右排列，放不下自动换行/限宽截断，不压右上 44px 按钮；
/// - bl/br 保持纵向依次排列；整体最多 3 个，槽位间不重叠、不压标题、不出界。
/// [bottomLeftExtra]/[bottomRightExtra] 用于保留原有的来源标签/时长集数标签。
class CardBadgeSlots extends StatelessWidget {
  final List<Badge> badges;
  final Widget? bottomLeftExtra;
  final Widget? bottomRightExtra;
  const CardBadgeSlots({
    super.key,
    required this.badges,
    this.bottomLeftExtra,
    this.bottomRightExtra,
  });

  Widget _pill(Badge b) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: BadgePill(b.text, tone: b.tone),
      );

  @override
  Widget build(BuildContext context) {
    final picked = pickCardBadges(badges);
    if (picked.isEmpty) return const SizedBox.shrink();
    final bySlot = <String, List<Badge>>{'tl': [], 'bl': [], 'br': []};
    for (final b in picked) {
      bySlot[b.slot]!.add(b);
    }
    final tl = bySlot['tl']!;
    final bl = bySlot['bl']!;
    final br = bySlot['br']!;
    final hasBottom = bl.isNotEmpty || br.isNotEmpty || bottomLeftExtra != null || bottomRightExtra != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部区域独立占位（不与底部槽位重叠）；右侧留出 44 给收藏等扣按钮。
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 44, 0),
            child: Align(
              alignment: Alignment.topLeft,
              child: ClipRect(
                child: SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 2,
                    alignment: WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [for (final b in tl) BadgePill(b.text, tone: b.tone)],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (hasBottom)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final b in bl) _pill(b),
                      if (bottomLeftExtra != null) bottomLeftExtra!,
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final b in br) _pill(b),
                      if (bottomRightExtra != null) bottomRightExtra!,
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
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
      final dirSrc = src.isNotEmpty ? src : item.src;
      final dirCover = MediaHubApi.coverUrl(dirSrc, item);
      return DirectoryCard(
        key: ValueKey('dir-card-${item.id}'),
        title: item.title,
        desc: item.desc,
        cover: dirCover,
        src: dirSrc,
        onTap: () => openDirectoryEntry(context, dirSrc, item),
      );
    }
    final img = MediaHubApi.coverUrl(src.isNotEmpty ? src : item.src, item);
    final badges = item.badges;
    final countTags = item.counts.isNotEmpty ? item.counts : imageTextTagLabels(item, src);
    final card = _buildCard(img, badges, countTags);
    return ValueListenableBuilder<bool>(
      valueListenable: Privacy.enabled,
      builder: (_, priv, __) => priv
          ? ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12), child: card)
          : card,
    );
  }

  Widget _sourceTag() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(color: const Color(0xA6000000), borderRadius: BorderRadius.circular(5)),
        child: Text(
          sourceLabel(src),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
        ),
      );

  Widget _cornerTag(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xA6000000),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
        ),
      );

  Widget _buildCard(String img, List<String> badges, [List<String> countTags = const []]) {
    final layout = UiLayout.current;
    final cornerText = item.eps > 1
        ? item.corner
        : (layout.showDuration ? item.corner : '');
    final metaParts = <String>[
      if (layout.showAuthor && item.author.isNotEmpty) item.author,
      if (layout.showScore && item.score.isNotEmpty) '热度 ${item.score}',
    ];
    final serverBadges = item.serverBadges;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            key: ValueKey('media-card-cover-${item.id}'),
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
                  if (serverBadges.isNotEmpty)
                    // 服务端 badges：按 tl/bl/br 三槽位渲染，保留来源标签；
                    // 右下已有服务端时长/集数 badge 时不再叠本地 cornerTag，避免时长重影。
                    Positioned.fill(
                      child: CardBadgeSlots(
                        key: ValueKey('card-badges-${item.id}'),
                        badges: serverBadges,
                        bottomLeftExtra: _sourceTag(),
                        bottomRightExtra: (serverBadges.any((b) => b.slot == 'br') || cornerText.isEmpty)
                            ? null
                            : _cornerTag(cornerText),
                      ),
                    )
                  else ...[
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
                      child: _sourceTag(),
                    ),
                    if (cornerText.isNotEmpty)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: _cornerTag(cornerText),
                      ),
                  ],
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
