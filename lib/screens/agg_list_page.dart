import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import '../widgets/route_image.dart';
import 'board98_page.dart';
import 'detail_page.dart';

/// 全站聚合页：/all/videos、/all/images、/all/posts
class AggListPage extends StatefulWidget {
  final String kind; // videos | images | posts
  final VoidCallback? onOpenSources;
  final VoidCallback? onSearch;
  const AggListPage({super.key, required this.kind, this.onOpenSources, this.onSearch, this.onSwipe});
  /// 左右滑动切换相邻聚合 tab（-1 上一个 / +1 下一个）。
  final ValueChanged<int>? onSwipe;

  @override
  State<AggListPage> createState() => _AggListPageState();
}

class _AggListPageState extends State<AggListPage> {
  final _items = <MediaItem>[];
  final _scroll = ScrollController();
  bool _loading = true;
  bool _loadingMore = false;
  bool _failed = false;
  bool _end = false;
  int _page = 1;
  String? _srcFilter;
  List<Map<String, dynamic>> _catalog = const [];
  List<String> _filters = [];
  bool _filtersReady = false;
  int _seq = 0;

  String get _apiKind => {'videos': 'video', 'images': 'image', 'posts': 'post'}[widget.kind] ?? 'video';
  String get _title => {'videos': '全站视频', 'images': '全站图文', 'posts': '全站帖子'}[widget.kind] ?? '全站聚合';
  String get _sub => {
        'videos': '各视频 / 短剧 / 本地源混排 · 点卡片直接看详情',
        'images': '各图集源聚合 · 点卡片看图文',
        'posts': '98堂 / 海角 / 草榴 帖子聚合',
      }[widget.kind] ??
      '';

  String get _filterPrefKey => 'mh_agg_filter_${widget.kind}';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _initFilters();
  }

  Future<void> _initFilters() async {
    final cat = await MediaHubApi.instance.aggFilters(_apiKind);
    var saved = <String>[];
    try {
      final sp = await SharedPreferences.getInstance();
      saved = sp.getStringList(_filterPrefKey) ?? <String>[];
    } catch (_) {}
    if (!mounted) return;
    final valid = <String>{};
    for (final s in cat) for (final t in ((s['tabs'] is List) ? s['tabs'] as List : const [])) { if (t is Map) valid.add('${s['src']}:${t['key']}'); }
    saved = saved.where(valid.contains).toList();
    setState(() { _catalog = cat; _filters = saved; _filtersReady = true; });
    _load(reset: true);
  }

  Future<void> _openFilters() async {
    var temp = List<String>.from(_filters);
    var fq = '';
    final expanded = <String>{};
    for (final f in temp) { final i = f.indexOf(':'); if (i > 0) expanded.add(f.substring(0, i)); }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final q = fq.trim().toLowerCase();
        final rows = <Map<String, dynamic>>[];
        for (final raw in _catalog) {
          final s = Map<String, dynamic>.from(raw);
          final tabs = ((s['tabs'] is List) ? s['tabs'] as List : const []).whereType<Map>().map((t) => Map<String, dynamic>.from(t)).toList();
          final hay = '${s['name'] ?? ''} ${s['src'] ?? ''} ${tabs.map((t) => '${t['label'] ?? ''} ${t['key'] ?? ''}').join(' ')}'.toLowerCase();
          if (q.isEmpty || hay.contains(q)) rows.add({...s, 'tabs': tabs});
        }
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.86,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                    child: Row(children: [
                      const Text('筛选', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      TextButton(onPressed: () { setSheet(() => temp.clear()); }, child: const Text('清空')),
                      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      onChanged: (v) => setSheet(() => fq = v),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索来源或分类',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (final s in rows) ...[
                          Builder(builder: (_) {
                            final src = '${s['src']}';
                            final tabs = s['tabs'] as List;
                            final sel = tabs.where((t) => temp.contains('$src:${t['key']}')).length;
                            final open = q.isNotEmpty || expanded.contains(src);
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                InkWell(
                                  onTap: () => setSheet(() { if (expanded.contains(src)) { expanded.remove(src); } else { expanded.add(src); } }),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
                                    child: Row(children: [
                                      Expanded(child: Text('${s['name'] ?? src}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
                                      Text('$sel/${tabs.length}', style: const TextStyle(fontSize: 11, color: AppColors.text3)),
                                      const SizedBox(width: 6),
                                      Icon(open ? Icons.expand_more : Icons.chevron_right, size: 20, color: AppColors.text3),
                                    ]),
                                  ),
                                ),
                                if (open)
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final t in tabs)
                                        FilterChip(
                                          label: Text('${t['label'] ?? t['key']}', style: const TextStyle(fontSize: 11)),
                                          selected: temp.contains('$src:${t['key']}'),
                                          onSelected: (v) => setSheet(() {
                                            final k = '$src:${t['key']}';
                                            if (v) { if (!temp.contains(k)) temp.add(k); } else { temp.remove(k); }
                                          }),
                                        ),
                                    ],
                                  ),
                              ],
                            );
                          }),
                        ],
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: AppColors.brand, minimumSize: const Size.fromHeight(44)),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          setState(() { _filters = temp; _srcFilter = null; });
                          try {
                            final sp = await SharedPreferences.getInstance();
                            if (temp.isEmpty) { await sp.remove(_filterPrefKey); } else { await sp.setStringList(_filterPrefKey, temp); }
                          } catch (_) {}
                          _load(reset: true);
                        },
                        child: Text(temp.isEmpty ? '显示全部内容' : '应用（${temp.length}）'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }

  @override
  void didUpdateWidget(covariant AggListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind) _load(reset: true);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || _loadingMore || _end) return;
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 500) _load();
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loadingMore || _end)) return;
    final seq = ++_seq;
    if (reset) {
      setState(() {
        _loading = true;
        _failed = false;
        _srcFilter = null;
        _items.clear();
        _page = 1;
        _end = false;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final r = await MediaHubApi.instance.aggList(_apiKind, page: _page, size: 24, filters: _filters.isEmpty ? null : _filters);
      if (!mounted || seq != _seq) return;
      final seen = _items.map((e) => '${e.src}/${e.id}').toSet();
      final add = <MediaItem>[];
      for (final it in r.items) {
        if (seen.add('${it.src}/${it.id}')) add.add(it);
      }
      setState(() {
        _items.addAll(add);
        _loading = false;
        _loadingMore = false;
        _end = r.items.isEmpty || add.isEmpty;
        _page += 1;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (reset) _failed = true;
      });
    }
  }

  SourceDef _sourceFor(MediaItem it) {
    return findSource(it.src) ??
        SourceDef(
          key: it.src,
          name: it.sub.isNotEmpty ? it.sub.split(' · ').first : it.src,
          group: '其他',
          desc: '',
          layout: 'poster',
          ratio: widget.kind == 'images' ? 'image' : 'video',
          actions: const ['筛选', '收藏', '我的'],
          tabs: const [TabDef('new', '最新')],
        );
  }

  void _open(MediaItem it) {
    if (it.src == '98t') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => Thread98Page(tid: it.id, title: it.title)));
      return;
    }
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: _sourceFor(it), item: it),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final isImage = widget.kind == 'images';
    final srcs = <String>[];
    for (final it in _items) { if (it.src.isNotEmpty && !srcs.contains(it.src)) srcs.add(it.src); }
    final shown = _srcFilter == null ? _items : _items.where((it) => it.src == _srcFilter).toList();
    final body = Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 10, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_title, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: .2)),
                        const SizedBox(height: 3),
                        Text(_sub, style: const TextStyle(fontSize: 11, color: AppColors.text3)),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: widget.onOpenSources,
                    tooltip: '来源',
                    icon: const Icon(Icons.layers_outlined, size: 21, color: AppColors.text2),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: PrivacyEyeButton(),
                  ),
                  IconButton(
                    onPressed: widget.onSearch,
                    tooltip: '搜索',
                    icon: const Icon(Icons.search, size: 22, color: AppColors.text2),
                  ),
                ],
              ),
            ),
            if (srcs.isNotEmpty)
              SizedBox(
                height: 38,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  scrollDirection: Axis.horizontal,
                  itemCount: srcs.length + 1,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (_, i) {
                    final key = i == 0 ? null : srcs[i - 1];
                    final on = key == _srcFilter;
                    final name = key == null ? '全部来源' : (findSource(key)?.name ?? key);
                    return ChoiceChip(
                      label: Text(name, style: TextStyle(fontSize: 11, color: on ? Colors.white : AppColors.text2)),
                      selected: on,
                      selectedColor: AppColors.brand,
                      backgroundColor: Colors.white,
                      side: BorderSide(color: on ? AppColors.brand : AppColors.border),
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _srcFilter = key),
                    );
                  },
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
              child: Row(children: [
                ActionChip(
                  backgroundColor: Colors.white,
                  side: const BorderSide(color: AppColors.border),
                  label: Text(_filters.isEmpty ? '筛选' : '筛选（${_filters.length}）', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                  onPressed: _openFilters,
                ),
                if (_filters.isNotEmpty) ...[
                  const SizedBox(width: 8),
                ],
              ]),
            ),
            if (_filters.isNotEmpty)
              SizedBox(
                height: 34,
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  scrollDirection: Axis.horizontal,
                  itemCount: _filters.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 6),
                  itemBuilder: (_, i) {
                    final k = _filters[i];
                    String label = k;
                    for (final s in _catalog) {
                      if ('${s['src']}:'.allMatches(k).isNotEmpty) {
                        for (final t in ((s['tabs'] is List) ? s['tabs'] as List : const [])) {
                          if (t is Map && '$k' == '${s['src']}:${t['key']}') { label = '${s['name']} · ${t['label']}'; }
                        }
                      }
                    }
                    return InputChip(
                      label: Text(label, style: const TextStyle(fontSize: 11)),
                      onDeleted: () async {
                        setState(() { _filters = List<String>.from(_filters)..remove(k); _srcFilter = null; });
                        try { final sp = await SharedPreferences.getInstance(); await sp.setStringList(_filterPrefKey, _filters); } catch (_) {}
                        _load(reset: true);
                      },
                    );
                  },
                ),
              ),
            if (!_filtersReady)
              const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator(minHeight: 2)),
            Expanded(
              child: _loading && _items.isEmpty
                  ? const Center(child: CupertinoActivityIndicator(radius: 14))
                  : _failed && _items.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('聚合内容加载失败', style: TextStyle(color: AppColors.text2)),
                              const SizedBox(height: 10),
                              CupertinoButton.filled(
                                color: AppColors.brand,
                                onPressed: () => _load(reset: true),
                                child: const Text('重试'),
                              ),
                            ],
                          ),
                        )
                      : _items.isEmpty
                          ? const Center(child: Text('暂时没有可聚合的内容', style: TextStyle(color: AppColors.text3)))
                          : RefreshIndicator(
                              color: AppColors.brand,
                              onRefresh: () => _load(reset: true),
                              child: widget.kind == 'posts'
                                  ? ListView.separated(
                                      controller: _scroll,
                                      physics: const AlwaysScrollableScrollPhysics(),
                                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                                      itemCount: shown.length + (_loadingMore ? 1 : 0),
                                      separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.border),
                                      itemBuilder: (_, i) {
                                        if (i >= shown.length) {
                                          return const Padding(
                                            padding: EdgeInsets.symmetric(vertical: 16),
                                            child: Center(child: CupertinoActivityIndicator(radius: 12)),
                                          );
                                        }
                                        final it = shown[i];
                                        final metaParts = <String>[
                                          if (it.author.isNotEmpty) it.author,
                                          if (it.sub.isNotEmpty && it.sub != it.author) it.sub,
                                          if (it.date.isNotEmpty) it.date,
                                        ];
                                        final cover = it.cover.isNotEmpty ? MediaHubApi.imageUrl(MediaHubApi.thumbUrl(it.cover, w: 400)) : '';
                                        return InkWell(
                                          onTap: () => _open(it),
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
                                                      if (metaParts.isNotEmpty) ...[
                                                        const SizedBox(height: 8),
                                                        Text(
                                                          metaParts.join(' · '),
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: const TextStyle(fontSize: 11, color: AppColors.text2),
                                                        ),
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
                                                        child: RouteImage(src: it.src, url: cover, cacheWidth: 320, fit: BoxFit.cover),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    )
                                  : GridView.builder(
                                      controller: _scroll,
                                      physics: const AlwaysScrollableScrollPhysics(),
                                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
                                      itemCount: shown.length + (_loadingMore ? 1 : 0),
                                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: 2,
                                        mainAxisSpacing: isImage ? 10 : 14,
                                        crossAxisSpacing: isImage ? 8 : 12,
                                        childAspectRatio: isImage ? (3 / 4) / 1.42 : (16 / 9) / 1.68,
                                      ),
                                      itemBuilder: (_, i) {
                                        if (i >= shown.length) {
                                          return const Center(child: CupertinoActivityIndicator(radius: 12));
                                        }
                                        final it = shown[i];
                                        return MediaCard(item: it, src: it.src, videoRatio: !isImage, onTap: () => _open(it));
                                      },
                                    ),
                            ),
            ),
          ],
        ),
      ),
    );
    if (widget.onSwipe == null) return body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v.abs() > 220) widget.onSwipe!(v < 0 ? 1 : -1);
      },
      child: body,
    );
  }
}
