import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../navigation/transitions.dart';
import '../theme/tokens.dart';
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

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (!_loading && !_loadingMore && !_end && _scroll.position.pixels > _scroll.position.maxScrollExtent - 400) _load();
    });
    _load();
  }

  @override
  void dispose() {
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
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: Text('作者 · ${widget.name}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: [
          if (widget.src == '98t' || widget.src == 'hjw')
            TextButton(onPressed: _crawling ? null : _crawl, child: Text(_crawling ? '抓取中…' : '抓取新帖', style: const TextStyle(fontSize: 11))),
        ],
      ),
      body: _loading && _items.isEmpty
          ? const Center(child: CupertinoActivityIndicator())
          : _items.isEmpty
              ? const Center(child: Text('没有找到该作者的作品', style: TextStyle(color: AppColors.text3, fontSize: 12)))
              : GridView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                  itemCount: _items.length + (_loadingMore ? 1 : 0),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 14, crossAxisSpacing: 12, childAspectRatio: (16 / 9) / 1.68),
                  itemBuilder: (_, i) {
                    if (i >= _items.length) return const Center(child: CupertinoActivityIndicator(radius: 12));
                    final it = _items[i];
                    return MediaCard(
                      item: it,
                      src: it.src.isNotEmpty ? it.src : widget.src,
                      videoRatio: true,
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
    _load();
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
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 14, crossAxisSpacing: 12, childAspectRatio: 3 / 4 / 1.42),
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
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 6, crossAxisSpacing: 6, childAspectRatio: 3 / 4),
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
                childCount: widget.count > 300 ? 300 : widget.count,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
