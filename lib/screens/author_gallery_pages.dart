import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' hide Badge;

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../navigation/transitions.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../widgets/img_placeholder.dart';
import '../widgets/privacy_eye.dart';
import '../widgets/media_card.dart';
import 'board98_page.dart';
import 'detail_page.dart';
import 'image_viewer_page.dart';
import 'player_page.dart';

class AuthorPage extends StatefulWidget {
  final String src;
  final String name;
  final String authorId;
  const AuthorPage({super.key, required this.src, required this.name, this.authorId = ''});

  @override
  State<AuthorPage> createState() => _AuthorPageState();
}

class _AuthorPageState extends State<AuthorPage> {
  final _items = <MediaItem>[];
  final _scroll = ScrollController();
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _end = false;
  bool _crawling = false;
  bool _following = false;
  bool _followBusy = false;
  int _followSeq = 0;
  bool _followTouched = false;
  int _filterTab = 0; // 0:作品 1:最新 3:图集（2:热门 为旧假筛选，已移除）
  bool get _supportsFollow => widget.src == 'hjw' || widget.src == '98t' || widget.src == 'caoliu';
  bool get _supportsCrawl => widget.src == '98t' || (widget.src == 'hjw' && widget.authorId.isNotEmpty);

  /// 当前列表里是否真实存在图集/图文条目（98t/hjw 等没有图集项的源不展示「图集」tab）。
  bool get _hasGalleryItems => _items.any((x) {
        final k = '${x.kind} ${x.type}'.toLowerCase();
        return RegExp(r'gallery|album|photo|\bimage\b|图集').hasMatch(k);
      });

  /// 当前源真实支持的筛选（不支持的 tab 直接隐藏，不显示假筛选）。
  List<MapEntry<int, String>> get _filterChoices {
    final src = findSource(widget.src);
    final supportsGallery = widget.src == 'hjw' || widget.src == '98t' || widget.src == 'cos' || src?.group == '图集类';
    return [
      const MapEntry(0, '作品'),
      const MapEntry(1, '最新'),
      if (supportsGallery && _hasGalleryItems) const MapEntry(3, '图集'),
    ];
  }

  Future<void> _initFollow() async {
    if (!_supportsFollow) return;
    final seq = ++_followSeq;
    try {
      final rows = await MediaHubApi.instance.followList();
      final key = widget.authorId.isNotEmpty ? widget.authorId : widget.name;
      final hit = rows
          .where((r) =>
              '${r['src'] ?? ''}' == widget.src &&
              (('${r['aid'] ?? ''}' == key) || ('${r['name'] ?? ''}' == widget.name)))
          .firstOrNull;
      // 被禁用关注（enabled=0/false）时不能显示已关注；
      // 异步结果晚到且用户已手动切换过关注状态时不得覆盖。
      final enabled = hit != null && _followFlag(hit['enabled']);
      if (!mounted || seq != _followSeq || _followTouched) return;
      setState(() => _following = enabled);
    } catch (_) {}
  }

  static bool _followFlag(dynamic v) {
    if (v == null) return true;
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = '$v'.trim().toLowerCase();
    return s != '0' && s != 'false' && s != 'no';
  }

  Future<void> _toggleFollow() async {
    if (_followBusy || !_supportsFollow) return;
    if (_following) {
      final ok = await showCupertinoDialog<bool>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: Text('取消关注 ${widget.name}？'),
          content: const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('不再追更新帖，已保存的内容不受影响。'),
          ),
          actions: [
            CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.of(ctx).pop(false), child: const Text('保留关注')),
            CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.of(ctx).pop(true), child: const Text('取消关注')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    // 用户手动操作后，晚到的 _initFollow 结果不得覆盖
    _followTouched = true;
    _followSeq++;
    setState(() => _followBusy = true);
    try {
      final aid = widget.authorId.isNotEmpty ? widget.authorId : widget.name;
      await MediaHubApi.instance.followToggle(src: widget.src, aid: aid, name: widget.name);
      if (mounted) setState(() => _following = !_following);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (!_loading && !_loadingMore && !_end && _scroll.position.pixels > _scroll.position.maxScrollExtent - 400) _load();
    });
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _initFollow();
    _load();
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _crawl() async {
    if (_crawling) return;
    setState(() => _crawling = true);
    try {
      if (widget.src == '98t') {
        await MediaHubApi.instance.t98CrawlAuthor(widget.name, 20);
      } else if (widget.src == 'hjw' && widget.authorId.isNotEmpty) {
        await MediaHubApi.instance.hjwCrawlAuthor(widget.authorId, 20);
      } else {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已提交抓取该作者最新帖子')));
      }
      Future.delayed(const Duration(seconds: 3), () { if (mounted) _load(); });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('抓取失败：$e')));
    } finally {
      if (mounted) setState(() => _crawling = false);
    }
  }

  Future<void> _load() async {
    setState(() => _loadingMore = _items.isNotEmpty);
    try {
      final r = widget.src == '98t'
          ? await MediaHubApi.instance.t98Author(widget.name, page: _page)
          : widget.src == 'hjw' && widget.authorId.isNotEmpty
              ? await MediaHubApi.instance.hjwAuthor(widget.authorId, page: _page)
              : await MediaHubApi.instance.sAuthor(widget.src, widget.name, aid: widget.authorId, page: _page);
      if (!mounted) return;
      setState(() {
        _items.addAll(r.items);
        _end = !r.hasMore || r.items.isEmpty;
        _page += 1;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _loadingMore = false; _end = true; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final src = findSource(widget.src);
    final isPost = (src != null && src.group == '帖子类') || widget.src == '98t';
    final isPortrait = _filterTab == 3 || (src != null && (src.group == '短剧类' || src.group == '图集类' || src.group == '帖子类'));
    final layout = UiLayout.current;
    final cols = isPost ? layout.postColumns : (isPortrait ? layout.galleryColumns : layout.videoColumns);
    final displayItems = _filterTab == 1
        ? _items.reversed.toList()
        : (_filterTab == 3 ? _items.where((x) => x.kind == 'image' || x.type == 'image' || x.type == 'gallery').toList() : _items);
    final shown = displayItems;
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: const Text('作者', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: const [PrivacyEyeButton()],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(color: AppColors.brand100, shape: BoxShape.circle),
                      child: Text(
                        widget.name.isNotEmpty ? widget.name.substring(0, 1) : '作',
                        style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: AppColors.accent),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          Text(src?.name ?? widget.src, style: const TextStyle(fontSize: 12, color: AppColors.text2)),
                        ],
                      ),
                    ),
                  ],
                ),
                if (_supportsFollow) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      FilledButton(
                        onPressed: _followBusy ? null : _toggleFollow,
                        child: Text(_following ? '已关注' : '＋ 关注'),
                      ),
                      if (_supportsCrawl) ...[
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: _crawling ? null : _crawl,
                          child: Text(_crawling ? '抓取中…' : '抓取新帖'),
                        ),
                      ],
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _filterChoices.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, idx) {
                      final choice = _filterChoices[idx];
                      final on = choice.key == _filterTab;
                      return ChoiceChip(
                        label: Text(choice.value),
                        selected: on,
                        onSelected: (_) => setState(() => _filterTab = choice.key),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading && _items.isEmpty
                ? const Center(child: CupertinoActivityIndicator())
                : shown.isEmpty
                    ? const Center(child: Text('没有找到该作者的作品', style: TextStyle(color: AppColors.text3, fontSize: 12)))
                    : GridView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                        itemCount: shown.length + (_loadingMore ? 1 : 0),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: 14,
                          crossAxisSpacing: 12,
                          mainAxisExtent: mediaGridMainAxisExtent(
                            context,
                            columns: cols,
                            imageAspect: isPortrait ? 3 / 4 : 16 / 9,
                            padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                            crossAxisSpacing: 12,
                            contentHeight: 66,
                          ),
                        ),
                        itemBuilder: (_, i) {
                          if (i >= shown.length) return const Center(child: CupertinoActivityIndicator(radius: 12));
                          final it = shown[i];
                          return MediaCard(
                            item: it,
                            src: it.src.isNotEmpty ? it.src : widget.src,
                            videoRatio: !isPortrait,
                            onTap: () {
                              if (widget.src == '98t') {
                                Navigator.of(context).push(CupertinoPageRoute(builder: (_) => Thread98Page(tid: it.id, title: it.title)));
                                return;
                              }
                              Navigator.of(context).push(CupertinoPageRoute(
                                builder: (_) => DetailPage(
                                  source: src ?? SourceDef(key: widget.src, name: widget.src, group: '其他', desc: '', layout: 'poster', ratio: 'video', actions: const [], tabs: const [TabDef('new', '最新')]),
                                  item: it,
                                ),
                              ));
                            },
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class GalleryPage extends StatefulWidget {
  const GalleryPage({super.key});

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _load();
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await MediaHubApi.instance.galList();
      if (mounted) setState(() { _items = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _img(int gid, int i, {bool thumb = false}) {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$base/api/gal/img?g=$gid&i=$i${thumb ? '&t=1' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('图集', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700))),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
              itemCount: _items.length,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: UiLayout.current.galleryColumns,
                mainAxisSpacing: 14,
                crossAxisSpacing: 12,
                mainAxisExtent: mediaGridMainAxisExtent(
                  context,
                  columns: UiLayout.current.galleryColumns,
                  imageAspect: 3 / 4,
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
                  crossAxisSpacing: 12,
                  contentHeight: 56,
                ),
              ),
              itemBuilder: (_, i) {
                final g = _items[i];
                final gid = int.tryParse('${g['id']}') ?? 0;
                final n = int.tryParse('${g['count']}') ?? 0;
                final gBadges = Badge.listFromJson(g['badges']);
                return InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                    builder: (_) => GalleryDetailPage(gid: gid, name: '${g['name'] ?? ''}', count: n),
                  )),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(13),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Container(color: const Color(0xFFE3EBE8)),
                              if (gid > 0)
                                PrivacyBlur(
                                  child: Image.network(
                                    _img(gid, 0, thumb: true),
                                    fit: BoxFit.cover,
                                    cacheWidth: 400,
                                    loadingBuilder: (_, child, progress) => progress == null ? child : const Center(child: CupertinoActivityIndicator(radius: 10)),
                                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                                  ),
                                ),
                              if (gBadges.isNotEmpty)
                                Positioned.fill(
                                  child: CardBadgeSlots(
                                    badges: gBadges,
                                    bottomLeftExtra: BadgePill('$n 图'),
                                  ),
                                )
                              else
                                Positioned(
                                  left: 6,
                                  bottom: 6,
                                  child: BadgePill('$n 图'),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text('${g['name'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class GalleryDetailPage extends StatefulWidget {
  final int gid;
  final String name;
  final int count;
  const GalleryDetailPage({super.key, required this.gid, required this.name, required this.count});

  @override
  State<GalleryDetailPage> createState() => _GalleryDetailPageState();
}

class _GalleryDetailPageState extends State<GalleryDetailPage> {
  List<Map<String, dynamic>> _videos = const [];
  int _gid = 0;
  int _count = 0;
  String _name = '';
  bool _videosLoaded = false;
  bool _galChecked = false;

  @override
  void initState() {
    super.initState();
    _gid = widget.gid;
    _count = widget.count;
    _name = widget.name;
    _loadVideos();
    _resolveCount();
  }

  Future<void> _loadVideos() async {
    try {
      final v = await MediaHubApi.instance.galVideos(_gid);
      if (mounted) setState(() => _videos = v);
    } catch (_) {} finally {
      if (mounted) setState(() => _videosLoaded = true);
    }
  }

  static int? _intOf(dynamic v) {
    if (v is num) return v.round();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  /// 兼容后端把旧 gid 映射为新 gid：id 命中或旧 id/别名命中都算同一图集。
  static bool _matchesGid(Map<String, dynamic> g, int gid) {
    if (_intOf(g['id']) == gid) return true;
    for (final k in const [
      'old_id', 'oldId', 'old_gid', 'oldGid', 'prev_id', 'prevId',
      'legacy_id', 'legacyId', 'alias_id', 'aliasId', 'origin_id', 'originId',
    ]) {
      if (_intOf(g[k]) == gid) return true;
    }
    for (final k in const ['aliases', 'old_ids', 'oldIds', 'old_gids', 'mapped_from']) {
      final a = g[k];
      if (a is List && a.any((e) => _intOf(e) == gid)) return true;
      if (a is Map && a.values.any((e) => _intOf(e) == gid)) return true;
    }
    return false;
  }

  /// 自强：widget.count 可能是 0 或旧值，进页拉 galList 按 gid 找到真实 count 刷新。
  Future<void> _resolveCount() async {
    try {
      final list = await MediaHubApi.instance.galList();
      Map<String, dynamic>? hit;
      for (final g in list) {
        if (_matchesGid(g, widget.gid)) {
          hit = g;
          break;
        }
      }
      if (hit == null && widget.name.trim().isNotEmpty) {
        for (final g in list) {
          if ('${g['name'] ?? ''}'.trim() == widget.name.trim()) {
            hit = g;
            break;
          }
        }
      }
      if (hit == null) return;
      final n = _intOf(hit['count']) ?? 0;
      final nid = _intOf(hit['id']);
      final nm = '${hit['name'] ?? ''}'.trim();
      if (!mounted) return;
      var reloadVideos = false;
      setState(() {
        if (nid != null && nid > 0 && nid != _gid) {
          _gid = nid;
          reloadVideos = true;
        }
        if (n > 0 || _count <= 0) _count = n;
        if (nm.isNotEmpty && _name.trim().isEmpty) _name = nm;
      });
      if (reloadVideos) unawaited(_loadVideos());
    } catch (_) {} finally {
      if (mounted) setState(() => _galChecked = true);
    }
  }

  String _img(int i, {bool thumb = false}) {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$base/api/gal/img?g=$_gid&i=$i${thumb ? '&t=1' : ''}';
  }

  void _open(int i) {
    final imgs = List.generate(_count, (k) => _img(k));
    Navigator.of(context).push(imageViewerRoute(ImageViewerPage(images: imgs, initialIndex: i, title: _name)));
  }

  @override
  Widget build(BuildContext context) {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final pending = _count <= 0 && !(_galChecked && _videosLoaded);
    final empty = !pending && _count <= 0 && _videos.isEmpty;
    final Widget body;
    if (pending) {
      body = const Center(child: CupertinoActivityIndicator(radius: 12));
    } else if (empty) {
      body = const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.photo_library_outlined, size: 34, color: AppColors.text3),
            SizedBox(height: 10),
            Text(
              '图集不存在或已移动',
              key: ValueKey('gal-empty'),
              style: TextStyle(fontSize: 13, color: AppColors.text2, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    } else {
      body = CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
              child: Text('$_count 张图${_videos.isNotEmpty ? ' · ${_videos.length} 个视频' : ''}', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
            ),
          ),
          if (_videos.isNotEmpty)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 152,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  scrollDirection: Axis.horizontal,
                  itemCount: _videos.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final v = _videos[i];
                    final idx = int.tryParse('${v['i']}') ?? i;
                    return InkWell(
                      onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                        builder: (_) => PlayerPage(
                          url: '$base/api/gal/vstream?g=$_gid&i=$idx',
                          title: '${v['name'] ?? '视频'}',
                          sourceName: '图集',
                          route: 'local',
                        ),
                      )),
                      child: Container(
                        width: 190,
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Container(color: const Color(0xFFE3EBE8)),
                                  PrivacyBlur(
                                    sigma: 8,
                                    child: Image.network(
                                      '$base/api/gal/vthumb?g=$_gid&i=$idx',
                                      fit: BoxFit.cover,
                                      cacheWidth: 300,
                                      loadingBuilder: (_, child, progress) => progress == null
                                          ? child
                                          : const ImgPlaceholder.loading(spinnerRadius: 8, iconSize: 16),
                                      errorBuilder: (_, __, ___) => const ImgPlaceholder.failed(iconSize: 16),
                                    ),
                                  ),
                                  const Center(child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 30)),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(8, 6, 8, 7),
                              child: Text('${v['name'] ?? '视频'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
            sliver: SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                mainAxisExtent: mediaGridMainAxisExtent(
                  context,
                  columns: 2,
                  imageAspect: 3 / 4,
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 0),
                  crossAxisSpacing: 10,
                  contentHeight: 0,
                ),
              ),
              delegate: SliverChildBuilderDelegate(
                (_, i) => InkWell(
                  onTap: () => _open(i),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: PrivacyBlur(
                      child: Image.network(
                        _img(i, thumb: true),
                        fit: BoxFit.cover,
                        cacheWidth: 300,
                        loadingBuilder: (_, child, progress) => progress == null
                            ? child
                            : const ImgPlaceholder.loading(spinnerRadius: 8),
                        errorBuilder: (_, __, ___) => const ImgPlaceholder.failed(),
                      ),
                    ),
                  ),
                ),
                childCount: _count,
              ),
            ),
          ),
        ],
      );
    }
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
      body: body,
    );
  }
}
