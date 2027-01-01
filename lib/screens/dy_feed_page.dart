import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../player/mh_video.dart';

import '../api/mediahub_api.dart';
import '../models/models.dart';
import '../state/privacy.dart';
import '../theme/tokens.dart';
import '../widgets/confirm_unlike.dart';
import '../widgets/route_image.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import 'detail_page.dart';
import 'global_feed_page.dart' show galleryItemHint, unplayableDetailHint;

/// 直连失败回退地址：走 m3u8 端点时显式 force_proxy=1，避免后端又分回直连形成死循环。
String dyFeedFallbackPlayUrl(String src, String id, {int ep = 1}) {
  final fallback = MediaHubApi.playUrl(src, id, ep: ep);
  if (!fallback.contains('/api/s/m3u8')) return fallback;
  return '$fallback${fallback.contains('?') ? '&' : '?'}force_proxy=1';
}

class DyFeedPage extends StatefulWidget {
  final SourceDef source;
  final List<MediaItem> items;
  final int initialIndex;
  /// 嵌入单源页（v5.1）：隐藏返回按钮、不自带 Scaffold，只保留竖向翻页/喜欢/详情跳转。
  final bool embedded;
  /// 快滑到底时通知外层续拉下一页。
  final VoidCallback? onLoadMore;
  const DyFeedPage({
    super.key,
    required this.source,
    required this.items,
    required this.initialIndex,
    this.embedded = false,
    this.onLoadMore,
  });

  @override
  State<DyFeedPage> createState() => _DyFeedPageState();
}

class _DyFeedPageState extends State<DyFeedPage> {
  late final PageController _pageController;
  late int _index;
  final Map<int, MhVideoController> _controllers = {};
  final Set<int> _loading = {};
  final Set<int> _liked = {};
  final Set<int> _nonPlayable = {};
  final Map<int, String> _nonPlayableHint = {};

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.items.isEmpty ? 0 : widget.items.length - 1);
    _pageController = PageController(initialPage: _index);
    Privacy.enabled.addListener(_onPrivacyChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ensure(_index, play: true);
      _ensure(_index + 1);
    });
  }

  void _onPrivacyChanged() {
    if (!mounted) return;
    if (Privacy.enabled.value) {
      for (final c in _controllers.values) {
        if (c.value.isPlaying) c.pause();
      }
      if (mounted) setState(() {});
    } else {
      _ensure(_index, play: true);
    }
  }

  Future<void> _ensure(int i, {bool play = false}) async {
    if (i < 0 || i >= widget.items.length) return;
    if (_nonPlayable.contains(i)) return;
    if (Privacy.enabled.value && _controllers[i] == null) return;
    var c = _controllers[i];
    if (c == null) {
      if (_loading.contains(i)) return;
      _loading.add(i);
      try {
        final it = widget.items[i];
        final pre = galleryItemHint(it);
        if (pre != null) {
          if (mounted) setState(() { _nonPlayable.add(i); _nonPlayableHint[i] = pre; });
          return;
        }
        final d = await MediaHubApi.instance.detail(widget.source.key, it.id);
        final hint = unplayableDetailHint(d);
        if (hint != null) {
          if (mounted) setState(() { _nonPlayable.add(i); _nonPlayableHint[i] = hint; });
          return;
        }
        final vid = d.id.isNotEmpty ? d.id : it.id;
        final epNo = d.eps.isNotEmpty && d.eps.first.ep > 0 ? d.eps.first.ep : 1;
        final info = await MediaHubApi.instance.playInfo(widget.source.key, vid, ep: epNo);
        var created = MhVideoController.networkUrl(Uri.parse(info.url), httpHeaders: info.headers);
        try {
          await created.initialize();
        } catch (_) {
          if (info.route == 'proxy') rethrow;
          // 回退裸 m3u8 前再次确认详情可播（图集/被限制条目不得回退去播）
          if (d.blocked || !d.playable) return;
          final fallback = dyFeedFallbackPlayUrl(widget.source.key, vid, ep: epNo);
          var switched = false;
          try {
            await created.openUrl(fallback, newHeaders: const {});
            switched = true;
          } catch (_) {}
          if (!switched) {
            try { await created.dispose(); } catch (_) {}
            created = MhVideoController.networkUrl(Uri.parse(fallback));
            await created.initialize();
          }
        }
        unawaited(created.setLooping(true));
        if (!mounted) {
          await created.dispose();
          return;
        }
        setState(() => _controllers[i] = created);
        c = created;
      } catch (_) {
        // 失败时保留封面和播放按钮，用户可重试
      } finally {
        _loading.remove(i);
      }
    }
    if (!mounted || c == null || !c.value.isInitialized) return;
    if (play && _index == i && !Privacy.enabled.value) {
      await c.play();
    }
  }

  void _pauseAllExcept(int keep) {
    for (final e in _controllers.entries) {
      if (e.key != keep && e.value.value.isPlaying) e.value.pause();
    }
  }

  void _disposeFar(int around) {
    final far = _controllers.keys.where((i) => (i - around).abs() > 2).toList();
    for (final i in far) {
      final c = _controllers.remove(i);
      c?.dispose();
    }
  }

  @override
  void dispose() {
    Privacy.enabled.removeListener(_onPrivacyChanged);
    for (final c in _controllers.values) {
      c.dispose();
    }
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _toggleLike(int i) async {
    if (i < 0 || i >= widget.items.length) return;
    final it = widget.items[i];
    final was = _liked.contains(i);
    if (was) {
      final ok = await confirmUnlike(context, title: it.title);
      if (!ok || !mounted) return;
    }
    setState(() { if (was) { _liked.remove(i); } else { _liked.add(i); } });
    try {
      await MediaHubApi.instance.tasteSet(src: it.src.isNotEmpty ? it.src : widget.source.key, vid: it.id, verdict: was ? '' : 'like', title: it.title, cover: it.cover, confirmed: was);
    } catch (_) {
      if (mounted) setState(() { if (was) { _liked.add(i); } else { _liked.remove(i); } });
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = Stack(
      children: [
        PageView.builder(
          controller: _pageController,
          scrollDirection: Axis.vertical,
          itemCount: widget.items.length,
          onPageChanged: (i) {
              _pauseAllExcept(i);
              setState(() => _index = i);
              _ensure(i, play: true);
              _ensure(i + 1);
              _disposeFar(i);
              if (widget.onLoadMore != null && i >= widget.items.length - 2) {
                widget.onLoadMore!();
              }
            },
            itemBuilder: (_, i) => _FeedPage(
              item: widget.items[i],
              srcKey: widget.items[i].src.isNotEmpty ? widget.items[i].src : widget.source.key,
              index: i,
              total: widget.items.length,
              controller: _controllers[i],
              liked: _liked.contains(i),
              nonPlayable: _nonPlayable.contains(i),
              nonPlayableHint: _nonPlayableHint[i],
              onTap: () async {
                if (_nonPlayable.contains(i)) {
                  _openDetail(i);
                  return;
                }
                final c = _controllers[i];
                if (c != null && c.value.isInitialized) {
                  if (c.value.isPlaying) {
                    await c.pause();
                  } else {
                    await c.play();
                  }
                  setState(() {});
                } else {
                  _ensure(i, play: true);
                }
              },
              onDoubleTap: () => _toggleLike(i),
              onLongPressStart: () => _controllers[i]?.setPlaybackSpeed(2.0),
              onLongPressEnd: () => _controllers[i]?.setPlaybackSpeed(1.0),
              onRetry: () => _ensure(i, play: true),
              onDetail: () => _openDetail(i),
        ),
        ),
        Positioned(
          right: 8,
          top: MediaQuery.of(context).padding.top + 4,
          child: const PrivacyEyeButton(dark: true),
        ),
        if (!widget.embedded)
          Positioned(
            left: 8,
            top: MediaQuery.of(context).padding.top + 4,
            child: Container(
              decoration: BoxDecoration(color: const Color(0x66000000), shape: BoxShape.circle, border: Border.all(color: const Color(0x22FFFFFF))),
              child: IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, color: Colors.white, size: 18),
              ),
            ),
          ),
      ],
    );
    if (widget.embedded) return content;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppStatusBarStyle.light,
      child: Scaffold(backgroundColor: Colors.black, body: content),
    );
  }

  void _openDetail(int i) {
    if (i < 0 || i >= widget.items.length) return;
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: widget.source, item: widget.items[i]),
    ));
  }
}

class _FeedPage extends StatelessWidget {
  final MediaItem item;
  /// 生效源 key（列表项可能不带 src，用外层 SourceDef.key 兜底，避免封面误走 dy 接口）。
  final String srcKey;
  final int index;
  final int total;
  final MhVideoController? controller;
  final bool liked;
  final bool nonPlayable;
  final String? nonPlayableHint;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;
  final VoidCallback onRetry;
  final VoidCallback onDetail;

  const _FeedPage({
    required this.item,
    required this.srcKey,
    required this.index,
    required this.total,
    required this.controller,
    required this.liked,
    this.nonPlayable = false,
    this.nonPlayableHint,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.onRetry,
    required this.onDetail,
  });

  @override
  Widget build(BuildContext context) {
    final img = MediaHubApi.coverUrl(srcKey, item);
    final c = controller;
    final ready = c != null && c.value.isInitialized && !c.value.hasError;
    final playing = ready && c.value.isPlaying;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      onLongPressStart: (_) => onLongPressStart(),
      onLongPressEnd: (_) => onLongPressEnd(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Container(color: const Color(0xFF0A1412)),
          if (ready)
            FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: c.value.size.width > 0 ? c.value.size.width : 1280,
                height: c.value.size.height > 0 ? c.value.size.height : 720,
                child: PrivacyVideo(
                  sigma: 12,
                  fallback: img.isNotEmpty ? RouteImage(src: srcKey, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()) : null,
                  child: c.buildVideo(),
                ),
              ),
            )
          else if (img.isNotEmpty)
            PrivacyBlur(sigma: 12, child: RouteImage(src: srcKey, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink())),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, .35, .65, 1],
                colors: [Color(0x55000000), Color(0x00000000), Color(0x44000000), Color(0xDD000000)],
              ),
            ),
          ),
          if (!playing && !nonPlayable)
            Center(
              child: InkWell(
                onTap: onRetry,
                customBorder: const CircleBorder(),
                child: Container(
                  width: 62,
                  height: 62,
                  decoration: const BoxDecoration(color: Color(0x77FFFFFF), shape: BoxShape.circle),
                  child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 36),
                ),
              ),
            ),
          if (nonPlayable)
            Center(
              child: Container(
                key: const ValueKey('dy-nonplayable-hint'),
                margin: const EdgeInsets.symmetric(horizontal: 34),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xAA000000),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0x33FFFFFF)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.photo_library_outlined, color: Colors.white70, size: 28),
                    const SizedBox(height: 6),
                    Text(nonPlayableHint ?? '图集内容 · 点击查看详情', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
          Positioned(
            right: 12,
            bottom: 130,
            child: Column(
              children: [
                _sideAction(Icons.favorite_rounded, liked ? '已喜欢' : '喜欢', liked ? AppColors.accent : Colors.white, onTap: onDoubleTap),
                const SizedBox(height: 18),
                _sideAction(Icons.info_outline_rounded, '详情', Colors.white, onTap: onDetail),
              ],
            ),
          ),
          Positioned(
            left: 16,
            right: 78,
            bottom: 28 + MediaQuery.of(context).padding.bottom,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const BadgePill('竖屏'),
                    const SizedBox(width: 6),
                    Text('${index + 1} / $total', style: const TextStyle(color: Colors.white60, fontSize: 10)),
                  ],
                ),
                const SizedBox(height: 8),
                PrivacyBlur(sigma: 10, child: Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700, height: 1.35))),
                const SizedBox(height: 8),
                Text(
                  item.author.isNotEmpty ? '@${item.author}' : '抖阴 · ${item.score.isNotEmpty ? "热度 ${item.score}" : "长按 2x 加速"}',
                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                ),
                const SizedBox(height: 14),
                const Text('上滑看下一条 · 左边缘右滑返回 · 点空白暂停/继续 · 双击喜欢', style: TextStyle(color: Colors.white38, fontSize: 10)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sideAction(IconData icon, String label, Color color, {VoidCallback? onTap}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: const BoxDecoration(color: Color(0x55000000), shape: BoxShape.circle),
            child: Icon(icon, color: color, size: 23),
          ),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 9, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}
