import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../services/image_decode.dart';
import '../theme/tokens.dart';
import '../widgets/download_job_row.dart';
import '../widgets/privacy_eye.dart';
import 'author_gallery_pages.dart';
import 'board98_page.dart';
import 'detail_page.dart';
import 'profile_page.dart';

class MePage extends StatefulWidget {
  const MePage({super.key});

  @override
  State<MePage> createState() => _MePageState();
}

class _MePageState extends State<MePage> {
  static const _tabs = [['like', '喜欢'], ['sub', '追更'], ['follow', '关注'], ['download', '下载']];
  String _tab = 'like';
  bool _loading = false;
  List<Map<String, dynamic>> _rows = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _rows = const [];
    });
    try {
      if (_tab == 'like') {
        final r = await MediaHubApi.instance.tasteList('like', size: 60);
        if (!mounted) return;
        setState(() {
          _rows = r.items;
          _loading = false;
        });
        return;
      }
      List<Map<String, dynamic>> rows;
      if (_tab == 'sub') rows = await MediaHubApi.instance.subs();
      else if (_tab == 'follow') rows = await MediaHubApi.instance.followList();
      else rows = await MediaHubApi.instance.jobs();
      if (!mounted) return;
      if (_tab == 'follow') rows = rows.where((r) => int.tryParse('${r['enabled'] ?? 1}') != 0).toList();
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _srcName(String key) {
    final s = findSource(key);
    return s?.name ?? key;
  }

  MediaItem _itemOf(Map<String, dynamic> r) {
    final id = '${r['id'] ?? r['vid'] ?? ''}';
    final src = '${r['src'] ?? ''}';
    final title = '${r['title'] ?? id}';
    final sub = _tab == 'sub'
        ? '${_srcName(src)} · ${r['total_eps'] ?? 0} 集 · 本地 ${r['local_eps'] ?? 0} · 待下 ${r['pending_eps'] ?? 0}'
        : _tab == 'download'
            ? '${_srcName(src)} · 完成 ${r['done'] ?? 0}/${r['total'] ?? '?'} 集${(r['failed'] ?? 0) != 0 ? ' · 失败 ${r['failed']}' : ''}'
            : _srcName(src);
    final kind = '${r['kind'] ?? ''}'.trim();
    return MediaItem(
      id: id,
      title: title,
      cover: '${r['cover'] ?? ''}',
      src: src,
      type: kind.isNotEmpty ? kind : (src == 'gal' ? 'gallery' : (src == '98t' ? 'post' : 'video')),
      kind: kind,
      sub: sub,
    );
  }

  /// 我的关注 → 作者聚合页。hjw / 98t / caoliu 走作者聚合页（带上 authorId/name），
  /// 其它源走通用 sAuthor 聚合（AuthorPage 内部按源选择接口）。
  void _openFollow(Map<String, dynamic> r) {
    final src = '${r['src'] ?? ''}';
    final name = '${r['name'] ?? r['aid'] ?? ''}';
    final aid = '${r['aid'] ?? ''}';
    if (src.isEmpty || name.isEmpty) return;
    final isAuthorSource = src == 'hjw' || src == '98t' || src == 'caoliu';
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => AuthorPage(
        src: src,
        // 98t 作者页按 uid 拉列表（name 传 uid），展示名服务端会回填
        name: src == '98t' && aid.isNotEmpty ? aid : name,
        authorId: isAuthorSource ? aid : '',
      ),
    ));
  }

  Future<void> _open(Map<String, dynamic> r) async {
    final it = _itemOf(r);
    if (it.id.isEmpty) return;
    if (it.src == 'gal') {
      final gid = int.tryParse(it.id) ?? 0;
      if (gid > 0) {
        int cnt = int.tryParse('${r['count'] ?? 0}') ?? 0;
        if (cnt <= 0) {
          try {
            final all = await MediaHubApi.instance.galList();
            final hit = all.firstWhere((e) => '${e['id']}' == '$gid', orElse: () => const {});
            cnt = int.tryParse('${hit['count'] ?? 0}') ?? 0;
          } catch (_) {}
        }
        if (!mounted) return;
        Navigator.of(context).push(CupertinoPageRoute(builder: (_) => GalleryDetailPage(gid: gid, name: it.title, count: cnt)));
        return;
      }
    }
    if (it.src == '98t') {
      if (it.id.isNotEmpty) {
        Navigator.of(context).push(CupertinoPageRoute(builder: (_) => Thread98Page(tid: it.id, title: it.title)));
        return;
      }
    }
    final src = findSource(it.src) ??
        SourceDef(
          key: it.src,
          name: _srcName(it.src),
          group: '其他',
          desc: '',
          layout: 'poster',
          ratio: 'video',
          actions: const [],
          tabs: const [TabDef('new', '最新')],
        );
    Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: it)));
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
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('我的', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
                        SizedBox(height: 3),
                        Text('喜欢、追更、关注、下载都在这里', style: TextStyle(fontSize: 11, color: AppColors.text2)),
                      ],
                    ),
                  ),
                  const PrivacyEyeButton(),
                  const SizedBox(width: 4),
                  IconButton(
                    onPressed: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const ProfilePage())),
                    icon: const Icon(Icons.settings_outlined, size: 22, color: AppColors.text),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: AppColors.border))),
              child: Row(
                children: [
                  for (final t in _tabs)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (_tab == t[0]) return;
                        setState(() => _tab = t[0]);
                        _load();
                      },
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(0, 9, 22, 9),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: _tab == t[0] ? AppColors.brand : Colors.transparent, width: 2.5),
                          ),
                        ),
                        child: Text(
                          t[1],
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: _tab == t[0] ? FontWeight.w700 : FontWeight.w500,
                            color: _tab == t[0] ? AppColors.text : AppColors.text2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator(radius: 14))
                  : _rows.isEmpty
                      ? Center(
                          child: Text(
                            _tab == 'like'
                                ? '还没有喜欢的内容'
                                : _tab == 'sub'
                                    ? '还没有追更的剧'
                                    : _tab == 'follow'
                                        ? '还没有关注的作者'
                                        : '还没有下载任务',
                            style: const TextStyle(fontSize: 12, color: AppColors.text3),
                          ),
                        )
                      : _tab == 'like'
                          ? GridView.builder(
                              padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
                              itemCount: _rows.length,
                              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisSpacing: 14,
                                crossAxisSpacing: 12,
                                // v4.2: 我的喜欢属于非单源混排，统一 3:4 竖卡避免同行留白
                                childAspectRatio: (3 / 4) / 1.42,
                              ),
                              itemBuilder: (_, i) {
                                final it = _itemOf(_rows[i]);
                                final img = MediaHubApi.imageUrl(it.cover);
                                return InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () => _open(_rows[i]),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      AspectRatio(
                                        aspectRatio: 3 / 4,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(12),
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              Container(color: AppColors.surface2),
                                              if (img.isNotEmpty)
                                                PrivacyBlur(
                                                  child: Image.network(
                                                    img,
                                                    fit: BoxFit.cover,
                                                    cacheWidth: ImageDecode.cacheWidthForCard((MediaQuery.of(context).size.width - 40) / 2, dpr: MediaQuery.of(context).devicePixelRatio),
                                                    loadingBuilder: (_, child, progress) => progress == null ? child : const Center(child: CupertinoActivityIndicator(radius: 9)),
                                                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                                                  ),
                                                ),
                                              Positioned(
                                                left: 6,
                                                bottom: 6,
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                                  decoration: BoxDecoration(color: const Color(0x99000000), borderRadius: BorderRadius.circular(5)),
                                                  child: Text(_srcName(it.src), style: const TextStyle(color: Colors.white, fontSize: 9)),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 7),
                                      PrivacyBlur(sigma: 8, child: Text(it.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.35))),
                                    ],
                                  ),
                                );
                              },
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                              itemCount: _rows.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 10),
                              itemBuilder: (_, i) {
                                final r = _rows[i];
                                final it = _itemOf(r);
                                if (_tab == 'download') {
                                  return DownloadJobRow(
                                    key: ValueKey('me-job-${r['src']}/${r['vid']}'),
                                    job: r,
                                    onChanged: _load,
                                    onDetail: () => _open(r),
                                  );
                                }
                                final title = _tab == 'follow' ? '${r['name'] ?? r['aid'] ?? ''}' : it.title;
                                final sub = _tab == 'follow'
                                    ? '${r['src'] == '98t' ? '98 作者' : r['src'] == 'hjw' ? '海角作者' : _srcName('${r['src']}')} · 每天抓最新帖'
                                    : it.sub;
                                return InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: _tab == 'follow' ? () => _openFollow(r) : () => _open(r),
                                  child: Container(
                                    padding: const EdgeInsets.all(13),
                                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(child: Text('$title ›', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.35))),
                                            if (_tab == 'follow')
                                              TextButton(
                                                onPressed: () async {
                                                  try {
                                                    await MediaHubApi.instance.followToggle(src: '${r['src']}', aid: '${r['aid']}', name: '${r['name'] ?? ''}');
                                                    if (mounted) setState(() => _rows = _rows.where((x) => x != r).toList());
                                                  } catch (_) {}
                                                },
                                                child: const Text('取消关注', style: TextStyle(fontSize: 10)),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 5),
                                        Text(sub, style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
