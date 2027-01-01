import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../widgets/confirm_unlike.dart';
import '../widgets/route_image.dart';
import '../widgets/privacy_eye.dart';
import 'author_gallery_pages.dart';
import 'board98_page.dart';
import 'detail_page.dart';

class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key});

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  String _verdict = 'like';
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
    setState(() => _loading = true);
    try {
      final r = await MediaHubApi.instance.tasteList(_verdict, size: 100);
      if (mounted) setState(() { _items = r.items; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _remove(Map<String, dynamic> it) async {
    final isLike = _verdict == 'like';
    if (isLike) {
      final ok = await confirmUnlike(context, title: '${it['title'] ?? ''}');
      if (!ok || !mounted) return;
    }
    try {
      await MediaHubApi.instance.tasteSet(src: '${it['src']}', vid: '${it['id']}', verdict: '', confirmed: isLike);
      if (mounted) setState(() => _items = _items.where((x) => x != it).toList());
    } catch (_) {}
  }

  /// 按服务端给的 url 判断跳到哪个页面（与 Web Fav.vue `if (it.url) router.push(it.url)` 对齐）。
  /// 返回 true 表示已处理；无法识别的 url 返回 false 交给兜底。
  Future<bool> _openUrl(Map<String, dynamic> it, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return false;
    if (segs.first == 't98' && segs.length >= 2) {
      final tid = segs[1];
      if (!mounted) return true;
      await Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => Thread98Page(tid: tid, title: '${it['title'] ?? ''}'),
      ));
      return true;
    }
    if (segs.first == 'gal' && segs.length >= 2) {
      final gid = int.tryParse(segs[1]) ?? 0;
      if (gid <= 0) return false;
      await _openGallery(it, gid);
      return true;
    }
    if (segs.first == 'v' && segs.length >= 3) {
      await _openDetail(it, segs[1], segs[2], ep: int.tryParse(uri.queryParameters['ep'] ?? '') ?? 0);
      return true;
    }
    if (segs.first == 'thread' && segs.length >= 2) {
      if (!mounted) return true;
      await Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => Thread98Page(tid: segs[1], title: '${it['title'] ?? ''}'),
      ));
      return true;
    }
    return false;
  }

  Future<void> _openGallery(Map<String, dynamic> it, int gid) async {
    var name = '${it['title'] ?? ''}';
    var count = 0;
    try {
      final list = await MediaHubApi.instance.galList();
      final hit = list.where((g) => int.tryParse('${g['id']}') == gid).firstOrNull;
      if (hit != null) {
        name = '${hit['name'] ?? name}';
        count = int.tryParse('${hit['count']}') ?? 0;
      }
    } catch (_) {}
    if (!mounted) return;
    await Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => GalleryDetailPage(gid: gid, name: name.isEmpty ? '图集 $gid' : name, count: count),
    ));
  }

  Future<void> _openDetail(Map<String, dynamic> it, String srcKey, String id, {int ep = 0}) async {
    final normalized = canonicalSrc(srcKey);
    if (normalized == '98t') {
      if (!mounted) return;
      await Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => Thread98Page(tid: id.isNotEmpty ? id : '${it['id']}', title: '${it['title'] ?? it['id']}'),
      ));
      return;
    }
    final src = findSource(normalized) ?? SourceDef(key: normalized, name: normalized, group: '其他', desc: '', layout: 'poster', ratio: 'video', actions: const [], tabs: const [TabDef('new', '最新')]);
    final item = MediaItem(
      id: id.isNotEmpty ? id : '${it['id']}',
      title: '${it['title'] ?? it['id']}',
      cover: '${it['cover'] ?? ''}',
      src: normalized,
      type: '${it['kind'] ?? 'video'}',
    );
    final epNo = ep > 0 ? ep : (int.tryParse('${it['ep'] ?? ''}') ?? 0);
    if (!mounted) return;
    await Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: item, initialEp: epNo)));
  }

  Future<void> _open(Map<String, dynamic> it) async {
    final rawSrc = '${it['src']}';
    final normalized = canonicalSrc(rawSrc);
    final kind = '${it['kind'] ?? ''}'.trim();
    // 1) 服务端返回的 url 最准（98t 帖子 / 图集 / 带 ep 的详情链接都靠它，客户端拼不出来）
    final url = '${it['url'] ?? ''}'.trim();
    if (url.isNotEmpty && await _openUrl(it, url)) return;
    // 2) 无可用 url：gal → 图集详情；98t 帖子 → 98 帖子页（/api/s/detail 对帖子返回的是不可播放结构）
    if (normalized == 'gal') {
      final gid = int.tryParse('${it['id']}') ?? 0;
      if (gid > 0) {
        await _openGallery(it, gid);
        return;
      }
    }
    if (normalized == '98t' || kind == 'post') {
      final tid = '${it['id']}'.trim();
      if (tid.isNotEmpty) {
        if (!mounted) return;
        await Navigator.of(context).push(CupertinoPageRoute(
          builder: (_) => Thread98Page(tid: tid, title: '${it['title'] ?? ''}'),
        ));
        return;
      }
    }
    await _openDetail(it, normalized, '${it['id']}');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: Text(_verdict == 'like' ? '我的喜欢' : '不喜欢清单', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          TextButton(
            onPressed: () {
              setState(() => _verdict = _verdict == 'like' ? 'ban' : 'like');
              _load();
            },
            child: Text(_verdict == 'like' ? '看不喜欢' : '看喜欢', style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : _items.isEmpty
              ? Center(child: Text(_verdict == 'like' ? '还没有喜欢的内容' : '没有不喜欢的内容', style: const TextStyle(color: AppColors.text3, fontSize: 12)))
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                  itemCount: _items.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: UiLayout.current.videoColumns,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 12,
                    childAspectRatio: UiLayout.current.videoColumns == 1 ? 1.35 : (16 / 9) / 1.68,
                  ),
                  itemBuilder: (_, i) {
                    final it = _items[i];
                    final img = MediaHubApi.coverUrl('${it['src'] ?? ''}', it);
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _open(it),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AspectRatio(
                            aspectRatio: 16 / 9,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Container(color: const Color(0xFFE3EBE8)),
                                  if (img.isNotEmpty) PrivacyBlur(child: RouteImage(src: '${it['src'] ?? ''}', url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink())),
                                  Positioned(
                                    right: 4,
                                    top: 4,
                                    child: IconButton(
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () => _remove(it),
                                      icon: const Icon(Icons.close_rounded, size: 17, color: Colors.white),
                                      style: IconButton.styleFrom(backgroundColor: const Color(0x88000000)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          PrivacyBlur(sigma: 8, child: Text('${it['title'] ?? it['id']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.35))),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}
