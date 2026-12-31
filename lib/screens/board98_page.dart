import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../widgets/media_card.dart';
import '../widgets/route_image.dart';
import '../widgets/privacy_eye.dart';
import 'author_gallery_pages.dart';
import 'image_viewer_page.dart';
import 'player_page.dart';
import 'source_workspace.dart';

class Board98Page extends StatefulWidget {
  final VoidCallback? onOpenSwitcher;
  const Board98Page({super.key, this.onOpenSwitcher});

  @override
  State<Board98Page> createState() => _Board98PageState();
}

class _Board98PageState extends State<Board98Page> {
  List<Map<String, dynamic>> _boards = const [];
  final _items = <MediaItem>[];
  final _scroll = ScrollController();
  int _fid = 155;
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _end = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (!_loading && !_loadingMore && !_end && _scroll.position.pixels > _scroll.position.maxScrollExtent - 400) _load();
    });
    _boot();
  }

  Future<void> _boot() async {
    _boards = await MediaHubApi.instance.t98Boards();
    if (mounted) setState(() {});
    _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool reset = false, int? fid}) async {
    if (reset) {
      _fid = fid ?? _fid;
      _page = 1;
      _end = false;
      setState(() {
        _items.clear();
        _loading = true;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    final seq = ++_seq;
    try {
      final r = await MediaHubApi.instance.t98Board(_fid, page: _page);
      if (!mounted || seq != _seq) return;
      final seen = _items.map((e) => e.id).toSet();
      final add = r.items.where((e) => seen.add(e.id)).toList();
      setState(() {
        _items.addAll(add);
        _end = !r.hasMore || add.isEmpty;
        _page += 1;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 2),
              child: Row(
                children: [
                  InkWell(
                    onTap: widget.onOpenSwitcher,
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('98堂', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                          Icon(Icons.expand_more_rounded, size: 18, color: AppColors.text2),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  const Text('论坛帖子 · 原创自拍', style: TextStyle(fontSize: 11, color: AppColors.text3)),
                  const SizedBox(width: 6),
                  const PrivacyEyeButton(),
                ],
              ),
            ),
            SizedBox(
              height: 38,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                scrollDirection: Axis.horizontal,
                itemCount: _boards.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final b = _boards[i];
                  final fid = int.tryParse('${b['fid']}') ?? 0;
                  final on = fid == _fid;
                  return ChoiceChip(
                    label: Text('${b['name'] ?? fid}', style: TextStyle(fontSize: 11, color: on ? Colors.white : AppColors.text2)),
                    selected: on,
                    selectedColor: AppColors.brand,
                    backgroundColor: Colors.white,
                    side: BorderSide(color: on ? AppColors.brand : AppColors.border),
                    showCheckmark: false,
                    onSelected: (_) => _load(reset: true, fid: fid),
                  );
                },
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragEnd: (d) {
                  final v = d.primaryVelocity ?? 0;
                  final cur = _boards.indexWhere((b) => (int.tryParse('${b['fid']}') ?? 0) == _fid);
                  final next = sourceTabSwipeTarget(_boards.length, cur, v);
                  if (next < 0) return;
                  final fid = int.tryParse('${_boards[next]['fid']}') ?? 0;
                  if (fid != 0) _load(reset: true, fid: fid);
                },
                child: _loading && _items.isEmpty
                  ? const Center(child: CupertinoActivityIndicator())
                  : _items.isEmpty
                      ? const Center(child: Text('这个板块暂时没有内容', style: TextStyle(color: AppColors.text3, fontSize: 12)))
                      : RefreshIndicator(
                          color: AppColors.brand,
                          onRefresh: () => _load(reset: true),
                          child: ListView.separated(
                            controller: _scroll,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                            itemCount: _items.length + (_loadingMore ? 1 : 0),
                            separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.border),
                            itemBuilder: (_, i) {
                              if (i >= _items.length) {
                                return const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 14),
                                  child: Center(child: CupertinoActivityIndicator(radius: 12)),
                                );
                              }
                              final it = _items[i];
                              final meta = <String>[
                                if (it.author.isNotEmpty) it.author,
                                if (it.date.isNotEmpty) it.date,
                                if (it.sub.isNotEmpty && it.sub != it.author) it.sub,
                              ];
                              final cover = it.cover.isNotEmpty ? MediaHubApi.imageUrl(MediaHubApi.thumbUrl(it.cover, w: 400)) : '';
                              return InkWell(
                                onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                                  builder: (_) => Thread98Page(tid: it.id, title: it.title),
                                )),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 15),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              it.title,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.48),
                                            ),
                                            if (meta.isNotEmpty) ...[
                                              const SizedBox(height: 8),
                                              Text(meta.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                                            ],
                                          ],
                                        ),
                                      ),
                                      if (cover.isNotEmpty) ...[
                                        const SizedBox(width: 14),
                                        SizedBox(
                                          width: 90,
                                          height: 120,
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(12),
                                            child: PrivacyBlur(
                                              child: RouteImage(src: '98t', url: cover, cacheWidth: 320, fit: BoxFit.cover),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class Thread98Page extends StatefulWidget {
  final String tid;
  final String title;
  const Thread98Page({super.key, required this.tid, required this.title});

  @override
  State<Thread98Page> createState() => _Thread98PageState();
}

class _Thread98PageState extends State<Thread98Page> {
  Map<String, dynamic>? _d;
  bool _loading = true;
  bool _crawling = false;
  String _crawlMsg = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await MediaHubApi.instance.t98Thread(widget.tid);
      if (mounted) setState(() { _d = d; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _crawl() async {
    if (_crawling) return;
    setState(() { _crawling = true; _crawlMsg = '正在抓取完整正文…'; });
    try {
      await MediaHubApi.instance.t98Crawl(widget.tid);
      for (var i = 0; i < 60; i++) {
        await Future.delayed(const Duration(seconds: 2));
        if (!mounted) return;
        final st = await MediaHubApi.instance.t98CrawlStatus(widget.tid);
        if (st['running'] != true) {
          setState(() { _crawlMsg = st['ok'] == true ? '已抓全正文' : '抓取失败：${st['err'] ?? '源站无响应'}'; });
          if (st['ok'] == true) await _load();
          break;
        }
      }
    } catch (e) {
      if (mounted) setState(() => _crawlMsg = '抓取失败：$e');
    } finally {
      if (mounted) setState(() => _crawling = false);
    }
  }

  String _imgUrl(int i) {
    final d = _d ?? {};
    final local = d['imgs_local'] is List ? d['imgs_local'] as List : const [];
    if (i < local.length && '${local[i]}'.isNotEmpty) return '${local[i]}';
    final imgs = d['imgs'] is List ? d['imgs'] as List : const [];
    if (i >= imgs.length) return '';
    return '/api/98t/pimg?w=400&url=${Uri.encodeQueryComponent('${imgs[i]}')}';
  }

  void _open(int i) {
    final d = _d ?? {};
    final imgs = d['imgs'] is List ? d['imgs'] as List : const [];
    if (imgs.isEmpty) return;
    final urls = [for (var k = 0; k < imgs.length; k++) _imgUrl(k)];
    Navigator.of(context).push(CupertinoPageRoute(builder: (_) => ImageViewerPage(images: urls, initialIndex: i, title: '${d['title'] ?? widget.title}')));
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final imgs = d != null && d['imgs'] is List ? d['imgs'] as List : const [];
    final magnets = d != null && d['magnets'] is List ? d['magnets'] as List : const [];
    final videos = d != null && d['videos'] is List ? d['videos'] as List : const [];
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: const Text('98堂 · 帖子', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : d == null || d['perm_blocked'] == true
              ? Center(child: Text('${d?['notice'] ?? '帖子加载失败或权限不足'}', style: const TextStyle(color: AppColors.text3, fontSize: 12)))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 30),
                  children: [
                    PrivacyBlur(sigma: 8, child: Text('${d['title'] ?? widget.title}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, height: 1.4))),
                    if ('${d['uid'] ?? ''}'.isNotEmpty) ...[
                      const SizedBox(height: 7),
                      InkWell(
                        onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                          builder: (_) => AuthorPage(src: '98t', name: '${d['uid']}'),
                        )),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.person_outline_rounded, size: 15, color: AppColors.text2),
                            const SizedBox(width: 4),
                            Text('${d['author'] ?? d['uid']}', style: const TextStyle(fontSize: 12, color: AppColors.brand, fontWeight: FontWeight.w600)),
                            const Icon(Icons.chevron_right_rounded, size: 16, color: AppColors.brand),
                          ],
                        ),
                      ),
                    ],
                    if (d['full'] != true && d['perm_blocked'] != true) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          OutlinedButton(
                            onPressed: _crawling ? null : _crawl,
                            child: Text(_crawling ? '抓取中…' : '抓取完整正文', style: const TextStyle(fontSize: 11)),
                          ),
                          if (_crawlMsg.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Expanded(child: Text(_crawlMsg, style: const TextStyle(fontSize: 10, color: AppColors.text3))),
                          ],
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    if ('${d['desc'] ?? ''}'.trim().isNotEmpty)
                      Text('${d['desc']}', style: const TextStyle(fontSize: 12, color: AppColors.text2, height: 1.65)),
                    const SizedBox(height: 12),
                    if (imgs.isNotEmpty)
                      GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: imgs.length,
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: 3 / 4),
                        itemBuilder: (_, i) => InkWell(
                          onTap: () => _open(i),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: PrivacyBlur(
                              child: RouteImage(
                                src: '98t',
                                url: MediaHubApi.imageUrl(_imgUrl(i)),
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (videos.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Text('视频', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      for (final v in videos.whereType<Map>()) ...[
                        InkWell(
                          onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                            builder: (_) => PlayerPage(
                              url: MediaHubApi.imageUrl('/api/98t/video?url=${Uri.encodeQueryComponent('${v['url'] ?? v['src'] ?? ''}')}'),
                              title: '${v['name'] ?? '视频'}',
                              sourceName: '98堂',
                              route: 'proxy',
                            ),
                          )),
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                            child: Row(children: [
                              const Icon(Icons.play_circle_fill_rounded, color: AppColors.brand, size: 24),
                              const SizedBox(width: 8),
                              Expanded(child: Text('${v['name'] ?? '视频'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
                            ]),
                          ),
                        ),
                      ],
                    ],
                    if (magnets.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      const Text('磁力资源', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      for (final m in magnets)
                        SelectableText('$m', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                    ],
                  ],
                ),
    );
  }
}
