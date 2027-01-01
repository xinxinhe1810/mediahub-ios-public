import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../navigation/transitions.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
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
  int _filterTab = 0; // 0:作品 1:最新 2:热门 3:图集
  static const _filterTabs = ['作品', '最新', '热门', '图集'];
  bool get _supportsFollow => widget.src == 'hjw' || widget.src == '98t' || widget.src == 'caoliu';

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
              : await MediaHubApi.instance.sAuthor(widget.src, widget.name, page: _page);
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
    final shown = displayItems.isNotEmpty ? displayItems : _items;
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
                      const SizedBox(width: 10),
                      OutlinedButton(
                        onPressed: _crawling ? null : _crawl,
                        child: Text(_crawling ? '抓取中…' : '抓取新帖'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _filterTabs.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, idx) {
                      final on = idx == _filterTab;
                      return ChoiceChip(
                        label: Text(_filterTabs[idx]),
                        selected: on,
                        onSelected: (_) => setState(() => _filterTab = idx),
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
                          childAspectRatio: cols == 1
                              ? (isPortrait ? .68 : 1.35)
                              : (isPortrait ? (3 / 4) / 1.42 : (16 / 9) / 1.68),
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
                childAspectRatio: UiLayout.current.galleryColumns == 1 ? .68 : 3 / 4 / 1.42,
              ),
              itemBuilder: (_, i) {
                final g = _items[i];
                final gid = int.tryParse('${g['id']}') ?? 0;
                final n = int.tryParse('${g['count']}') ?? 0;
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

  @override
  void initState() {
    super.initState();
    MediaHubApi.instance.galVideos(widget.gid).then((v) {
      if (mounted) setState(() => _videos = v);
    });
  }

  String _img(int i, {bool thumb = false}) {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$base/api/gal/img?g=${widget.gid}&i=$i${thumb ? '&t=1' : ''}';
  }

  void _open(int i) {
    final imgs = List.generate(widget.count, (k) => _img(k));
    Navigator.of(context).push(imageViewerRoute(ImageViewerPage(images: imgs, initialIndex: i, title: widget.name)));
  }

  @override
  Widget build(BuildContext context) {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
              child: Text('${widget.count} 张图${_videos.isNotEmpty ? ' · ${_videos.length} 个视频' : ''}', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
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
                          url: '$base/api/gal/vstream?g=${widget.gid}&i=$idx',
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
                                      '$base/api/gal/vthumb?g=${widget.gid}&i=$idx',
                                      fit: BoxFit.cover,
                                      cacheWidth: 300,
                                      loadingBuilder: (_, child, progress) => progress == null ? child : const Center(child: CupertinoActivityIndicator(radius: 8)),
                                      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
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
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: 3 / 4),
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
                        loadingBuilder: (_, child, progress) => progress == null ? child : Container(color: const Color(0xFFE3EBE8), alignment: Alignment.center, child: const CupertinoActivityIndicator(radius: 8)),
                        errorBuilder: (_, __, ___) => Container(color: AppColors.surface2),
                      ),
                    ),
                  ),
                ),
                childCount: widget.count,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
