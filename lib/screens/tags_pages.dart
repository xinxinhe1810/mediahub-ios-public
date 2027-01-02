import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../widgets/media_card.dart';
import '../widgets/route_image.dart';
import '../widgets/privacy_eye.dart';
import 'board98_page.dart';
import 'detail_page.dart';

/// 标签列表页：src 为空=全站标签广场，否则=单源标签聚合。
class TagsPage extends StatefulWidget {
  final String? src;
  final String title;
  const TagsPage({super.key, this.src, this.title = ''});

  @override
  State<TagsPage> createState() => _TagsPageState();
}

class _TagsPageState extends State<TagsPage> {
  List<Map<String, dynamic>> _tags = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final tags = await MediaHubApi.instance.tagList(src: widget.src, limit: 300);
    if (mounted) setState(() { _tags = tags; _loading = false; });
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.src == null || widget.src!.isEmpty ? '全站标签广场' : '${widget.title.isEmpty ? widget.src : widget.title} · 标签';
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: const [PrivacyEyeButton(), SizedBox(width: 4)],
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : _tags.isEmpty
              ? const Center(child: Text('还没有可聚合的标签', style: TextStyle(color: AppColors.text3, fontSize: 12)))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                  itemCount: _tags.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final t = _tags[i];
                    final tag = '${t['tag'] ?? ''}';
                    final count = t['count'] ?? 0;
                    final sample = t['sample'] is Map ? (t['sample'] as Map) : const {};
                    final tagSrc = '${sample['src'] ?? widget.src ?? ''}';
                    final cover = MediaHubApi.coverUrl(
                      tagSrc,
                      {'cover': '${t['cover'] ?? ''}', 'id': '${sample['id'] ?? ''}'},
                      w: 200,
                    );
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                        builder: (_) => TagItemsPage(src: widget.src, tags: [tag], title: '#$tag'),
                      )),
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(9),
                              child: SizedBox(
                                width: 66,
                                height: 44,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Container(color: const Color(0xFFE3EBE8)),
                                    if (cover.isNotEmpty)
                                      PrivacyBlur(
                                        sigma: 8,
                                        child: RouteImage(
                                          src: tagSrc,
                                          url: cover,
                                          fit: BoxFit.cover,
                                          errorWidget: const SizedBox.shrink(),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('#$tag', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                  const SizedBox(height: 3),
                                  Text('$count 条内容${widget.src == null || widget.src!.isEmpty ? ' · 全站' : ''}', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                                  if (widget.src == null || widget.src!.isEmpty)
                                    Text(
                                      (t['srcs'] is Map ? (t['srcs'] as Map).keys.map((k) => sourceLabel('$k')).take(3).join(' / ') : ''),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 9, color: AppColors.text3),
                                    ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right_rounded, color: AppColors.text3),
                          ],
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

/// 某个标签（或一组相似标签）下的内容列表。
class TagItemsPage extends StatefulWidget {
  final String? src;
  final List<String> tags;
  final String title;
  final String? excludeId;
  const TagItemsPage({super.key, this.src, required this.tags, this.title = '', this.excludeId});

  @override
  State<TagItemsPage> createState() => _TagItemsPageState();
}

class _TagItemsPageState extends State<TagItemsPage> {
  List<MediaItem> _items = const [];
  bool _loading = true;
  String _error = '';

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
      final src = (widget.src == null || widget.src!.trim().isEmpty)
          ? null
          : canonicalSrc(widget.src!.trim());
      final exclude = widget.excludeId?.trim() ?? '';
      var rows = await MediaHubApi.instance.tagItems(
        tags: widget.tags,
        src: src,
        excludeId: exclude.isEmpty ? null : exclude,
      );
      // v5.16: 从详情点标签时带 exclude 排除当前条目；若排除后为空（该标签只有
      // 当前这一条），回退不带 exclude 再请求一次，避免“刚从这个标签点进来却空列表”。
      // 后端后续也会在排除后为空时不过滤，这里做客户端兜底，两者兼容。
      if (rows.isEmpty && exclude.isNotEmpty) {
        rows = await MediaHubApi.instance.tagItems(tags: widget.tags, src: src);
      }
      if (!mounted) return;
      setState(() { _items = rows; _loading = false; _error = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _error = '加载失败，点击重试'; });
    }
  }

  void _open(MediaItem it) {
    final key = canonicalSrc(it.src.isNotEmpty ? it.src : (widget.src ?? ''));
    if (key.isEmpty || it.id.isEmpty) return;
    if (key == '98t') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => Thread98Page(tid: it.id, title: it.title)));
      return;
    }
    final src = findSource(key) ?? SourceDef(
      key: key,
      name: key,
      group: '其他', desc: '', layout: 'poster', ratio: 'video', actions: const [],
      tabs: const [TabDef('new', '最新')],
    );
    Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: it)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: Text(widget.title.isEmpty ? widget.tags.map((t) => '#$t').join(' ') : widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: const [PrivacyEyeButton(), SizedBox(width: 4)],
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : _error.isNotEmpty
              ? Center(child: TextButton(onPressed: () { setState(() { _loading = true; _error = ''; }); _load(); }, child: Text(_error, style: const TextStyle(color: AppColors.text3, fontSize: 12))))
          : _items.isEmpty
              ? Center(
                  child: Text(
                    (widget.excludeId != null && widget.excludeId!.trim().isNotEmpty)
                        ? '该标签下暂无其它内容'
                        : '该标签下暂时没有更多内容',
                    style: const TextStyle(color: AppColors.text3, fontSize: 12),
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                  itemCount: _items.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: UiLayout.current.videoColumns,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 12,
                    // v4.2: 非单源混排列表统一 3:4，避免同行横竖混排留白
                    childAspectRatio: UiLayout.current.videoColumns == 1 ? .68 : (3 / 4) / 1.42,
                  ),
                  itemBuilder: (_, i) {
                    final it = _items[i];
                    return MediaCard(item: it, src: canonicalSrc(it.src.isNotEmpty ? it.src : (widget.src ?? '')), videoRatio: false, onTap: () => _open(it));
                  },
                ),
    );
  }
}
