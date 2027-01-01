import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../widgets/confirm_unlike.dart';
import '../widgets/media_card.dart';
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

  Future<void> _open(Map<String, dynamic> it) async {
    await openTasteEntry(context, it);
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
                    mainAxisExtent: mediaGridMainAxisExtent(
                      context,
                      columns: UiLayout.current.videoColumns,
                      imageAspect: 16 / 9,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                      crossAxisSpacing: 12,
                      contentHeight: 62,
                    ),
                  ),
                  itemBuilder: (_, i) {
                    final it = _items[i];
                    final srcKey = canonicalSrc('${it['src'] ?? ''}');
                    final img = MediaHubApi.coverUrl(srcKey, {
                      'cover': it['cover'] ?? '',
                      'id': tasteEntryId(it),
                    });
                    final tags = imageTextTagLabels(MediaItem.fromJson({...it, 'src': srcKey}), srcKey);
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
                                  if (tags.isNotEmpty) Positioned.fill(child: MediaCountTags(labels: tags, alignment: Alignment.topLeft)),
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

/// 统一的「我的喜欢/不喜欢」条目路由：url 优先（98t/gal/v?ep=3/thread），
/// 其次按 src/id 兜底；me_page 与 FavoritesPage 共用，避免两处行为不一致。
Future<bool> openTasteUrl(BuildContext context, Map<String, dynamic> it, String url) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segs.isEmpty) return false;
  final epParam = int.tryParse(uri.queryParameters['ep'] ?? '') ?? 0;
  if ((segs.first == 't98' || segs.first == '98t') && segs.length >= 2) {
    final tid = segs[1];
    if (!context.mounted) return true;
    await Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => Thread98Page(tid: tid, title: '${it['title'] ?? ''}'),
    ));
    return true;
  }
  if (segs.first == 'gal' && segs.length >= 2) {
    final gid = int.tryParse(segs[1]) ?? 0;
    if (gid <= 0) return false;
    await openTasteGallery(context, it, gid);
    return true;
  }
  if ((segs.first == 'v' || segs.first == 'video' || segs.first == 'detail') && segs.length >= 3) {
    await openTasteDetail(context, it, segs[1], segs[2], ep: epParam);
    return true;
  }
  if ((segs.first == 'thread' || segs.first == 'post') && segs.length >= 2) {
    if (!context.mounted) return true;
    await Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => Thread98Page(tid: segs[1], title: '${it['title'] ?? ''}'),
    ));
    return true;
  }
  return false;
}

Future<void> openTasteGallery(BuildContext context, Map<String, dynamic> it, int gid) async {
  var name = '${it['title'] ?? ''}';
  var count = int.tryParse('${it['count'] ?? 0}') ?? 0;
  try {
    final list = await MediaHubApi.instance.galList();
    final hit = list.where((g) => int.tryParse('${g['id']}') == gid).firstOrNull;
    if (hit != null) {
      name = '${hit['name'] ?? name}';
      count = int.tryParse('${hit['count']}') ?? 0;
    }
  } catch (_) {}
  if (!context.mounted) return;
  await Navigator.of(context).push(CupertinoPageRoute(
    builder: (_) => GalleryDetailPage(gid: gid, name: name.isEmpty ? '图集 $gid' : name, count: count),
  ));
}

/// 统一取条目 id：/api/sub/list 与 /api/jobs 行只有 vid 没有 id，
/// 列表项有时也会返回空字符串 id，需回退到 vid，否则会用空 id 打开详情。
String tasteEntryId(Map<String, dynamic> it) {
  final id = '${it['id'] ?? ''}'.trim();
  if (id.isNotEmpty) return id;
  return '${it['vid'] ?? ''}'.trim();
}

Future<void> openTasteDetail(BuildContext context, Map<String, dynamic> it, String srcKey, String id, {int ep = 0}) async {
  final normalized = canonicalSrc(srcKey.isNotEmpty ? srcKey : '${it['src'] ?? ''}');
  final effectiveId = id.trim().isNotEmpty ? id.trim() : tasteEntryId(it);
  if (normalized == '98t') {
    if (!context.mounted) return;
    await Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => Thread98Page(tid: effectiveId, title: '${it['title'] ?? effectiveId}'),
    ));
    return;
  }
  final src = findSource(normalized) ??
      SourceDef(key: normalized, name: normalized, group: '其他', desc: '', layout: 'poster', ratio: 'video', actions: const [], tabs: const [TabDef('new', '最新')]);
  final item = MediaItem(
    id: effectiveId,
    title: '${it['title'] ?? effectiveId}',
    cover: '${it['cover'] ?? ''}',
    src: normalized,
    type: '${it['kind'] ?? 'video'}',
  );
  final epNo = ep > 0 ? ep : (int.tryParse('${it['ep'] ?? ''}') ?? 0);
  if (!context.mounted) return;
  await Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: item, initialEp: epNo)));
}

Future<void> openTasteEntry(BuildContext context, Map<String, dynamic> it) async {
  final rawSrc = '${it['src'] ?? ''}';
  final normalized = canonicalSrc(rawSrc);
  final kind = '${it['kind'] ?? ''}'.trim();
  final entryId = tasteEntryId(it);
  // 1) 服务端返回的 url 最准（即便 src/id 为空也能跳）
  final url = '${it['url'] ?? ''}'.trim();
  if (url.isNotEmpty && await openTasteUrl(context, it, url)) return;
  // 2) 无可用 url：gal → 图集详情；98t 帖子 → 98 帖子页
  if (normalized == 'gal') {
    final gid = int.tryParse(entryId) ?? 0;
    if (gid > 0) {
      await openTasteGallery(context, it, gid);
      return;
    }
  }
  if (normalized == '98t' || kind == 'post') {
    final tid = entryId;
    if (tid.isNotEmpty) {
      if (!context.mounted) return;
      await Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => Thread98Page(tid: tid, title: '${it['title'] ?? ''}'),
      ));
      return;
    }
  }
  await openTasteDetail(context, it, normalized, entryId);
}
