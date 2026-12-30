import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import 'board98_page.dart';
import 'detail_page.dart';

/// 全站聚合页：/all/videos、/all/images、/all/posts
class AggListPage extends StatefulWidget {
  final String kind; // videos | images | posts
  final VoidCallback? onOpenSources;
  final VoidCallback? onSearch;
  const AggListPage({super.key, required this.kind, this.onOpenSources, this.onSearch});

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
    setState(() { _catalog = cat; _filters = saved; _filtersReady = true; });
    _load(reset: true);
  }

  Future<void> _openFilters() async {
    var temp = List<String>.from(_filters);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Text('按来源分类筛选', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  TextButton(onPressed: () { setSheet(() => temp.clear()); }, child: const Text('清空')),
                  TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('收起')),
                ]),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final s in _catalog) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 8, bottom: 4),
                          child: Text('${s['name'] ?? s['src']}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        ),
                        for (final t in ((s['tabs'] is List) ? s['tabs'] as List : const []))
                          if (t is Map)
                            CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: temp.contains('${s['src']}:${t['key']}'),
                              title: Text('${t['label'] ?? t['key']}', style: const TextStyle(fontSize: 12)),
                              onChanged: (v) {
                                final k = '${s['src']}:${t['key']}';
                                setSheet(() { if (v == true) { if (!temp.contains(k)) temp.add(k); } else { temp.remove(k); } });
                              },
                            ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: AppColors.brand),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      setState(() { _filters = temp; _srcFilter = null; });
                      try {
                        final sp = await SharedPreferences.getInstance();
                        if (temp.isEmpty) { await sp.remove(_filterPrefKey); } else { await sp.setStringList(_filterPrefKey, temp); }
                      } catch (_) {}
                      _load(reset: true);
                    },
                    child: const Text('应用筛选'),
                  ),
                ),
              ],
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
    return Scaffold(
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
                        Text(_sub, style: const TextStyle(fontSize: 10, color: AppColors.text3)),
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
                    icon: const Icon(Icons.search_rounded, size: 22, color: AppColors.text2),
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
                  TextButton(onPressed: () async { setState(() { _filters = []; _srcFilter = null; }); try { final sp = await SharedPreferences.getInstance(); await sp.remove(_filterPrefKey); } catch (_) {} _load(reset: true); }, child: const Text('清空', style: TextStyle(fontSize: 11))),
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
                      label: Text(label, style: const TextStyle(fontSize: 10)),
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
                              child: GridView.builder(
                                controller: _scroll,
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
                                itemCount: shown.length + (_loadingMore ? 1 : 0),
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 2,
                                  mainAxisSpacing: 14,
                                  crossAxisSpacing: 12,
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
  }
}
