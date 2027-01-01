import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../services/reason_text.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import '../widgets/top_tab_bar.dart';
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
  String _reason = '';
  String _notice = '';
  bool _fetching = false;
  String _failedMsg = '';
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
  int _gridCols = 2;

  /// 当前生效筛选：选了具体源时只保留 src: 属于当前源的条件。
  List<String> get _activeFilters {
    if (_srcFilter == null) return _filters;
    final p = '$_srcFilter:';
    return _filters.where((f) => f.startsWith(p)).toList();
  }

  Future<void> _saveFilters() async {
    try {
      final sp = await SharedPreferences.getInstance();
      if (_filters.isEmpty) {
        await sp.remove(_filterPrefKey);
      } else {
        await sp.setStringList(_filterPrefKey, _filters);
      }
    } catch (_) {}
  }

  /// 切换来源筛选（v5.1）：选具体源时移除其它源已选条件并写回；切回全部不恢复已移除条件。
  Future<void> _setSourceFilter(String? key) async {
    if (key == _srcFilter) return;
    setState(() {
      _srcFilter = key;
      if (key != null) {
        final p = '$key:';
        _filters = _filters.where((f) => f.startsWith(p)).toList();
      }
    });
    await _saveFilters();
    if (mounted) _load(reset: true);
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _initFilters();
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  /// 后端 /api/agg/filters 每个 tab 可能带二级分类 cats（[{id,name}]）。
  /// 以 name 作为条件值（src:tab:cat）；兼容字符串/缺字段。
  static List<Map<String, String>> _tabCats(dynamic tab) {
    if (tab is! Map) return const [];
    final raw = tab['cats'];
    if (raw is! List) return const [];
    final out = <Map<String, String>>[];
    for (final e in raw) {
      if (e is Map) {
        final name = '${e['name'] ?? e['label'] ?? e['title'] ?? e['id'] ?? ''}'.trim();
        if (name.isEmpty) continue;
        out.add({'id': '${e['id'] ?? name}', 'name': name});
      } else {
        final name = '$e'.trim();
        if (name.isNotEmpty) out.add({'id': name, 'name': name});
      }
    }
    return out;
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
    for (final s in cat) {
      final src = '${s['src']}';
      for (final t in (s['tabs'] is List ? s['tabs'] as List : const [])) {
        if (t is! Map) continue;
        final tabKey = '${t['key']}';
        valid.add('$src:$tabKey');
        for (final c in _tabCats(t)) {
          valid.add('$src:$tabKey:${c['name']}');
        }
      }
    }
    saved = saved.where(valid.contains).toList();
    setState(() { _catalog = cat; _filters = saved; _filtersReady = true; });
    _load(reset: true);
  }

  /// 二级分类展示过滤：只有一个且与一级 tab 同名（如 b103/高清中文字幕）时隐藏冗余项。
  static List<Map<String, String>> _visibleCats(Map tab) {
    final cats = _tabCats(tab);
    if (cats.length != 1) return cats;
    final label = '${tab['label'] ?? tab['key'] ?? ''}'.trim();
    final key = '${tab['key'] ?? ''}'.trim();
    final only = cats.first['name']!.trim();
    if (only == label || only == key) return const [];
    return cats;
  }

  Future<void> _openFilters() async {
    final active = _activeFilters;
    var temp = List<String>.from(active);
    var fq = '';
    final expanded = <String>{};
    if (_srcFilter != null) expanded.add(_srcFilter!);
    for (final f in temp) { final i = f.indexOf(':'); if (i > 0) expanded.add(f.substring(0, i)); }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final q = fq.trim().toLowerCase();
        final rows = <Map<String, dynamic>>[];
        for (final raw in _catalog) {
          // 选中具体源时面板只列这个源的分类（搜索也不能搜出别的源）
          if (_srcFilter != null && '${raw['src']}' != _srcFilter) continue;
          final s = Map<String, dynamic>.from(raw);
          final tabs = ((s['tabs'] is List) ? s['tabs'] as List : const []).whereType<Map>().map((t) => Map<String, dynamic>.from(t)).toList();
          final hay = '${s['name'] ?? ''} ${s['src'] ?? ''} ${tabs.map((t) => '${t['label'] ?? ''} ${t['key'] ?? ''} ${_tabCats(t).map((c) => c['name']).join(' ')}').join(' ')}'.toLowerCase();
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
                      const SizedBox(width: 10),
                      Text(
                        '已选 ${temp.length} 项',
                        key: const ValueKey('agg-filter-selected-count'),
                        style: const TextStyle(fontSize: 12, color: AppColors.text2, fontWeight: FontWeight.w500),
                      ),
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
                            var total = 0;
                            for (final t in tabs) {
                              total += 1;
                              if (t is Map) total += _tabCats(t).length;
                            }
                            final sel = temp.where((f) => f.startsWith('$src:')).length;
                            final open = q.isNotEmpty || expanded.contains(src);
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                InkWell(
                                  key: ValueKey('agg-filter-row-$src'),
                                  onTap: () => setSheet(() { if (expanded.contains(src)) { expanded.remove(src); } else { expanded.add(src); } }),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
                                    child: Row(children: [
                                      Expanded(child: Text('${s['name'] ?? src}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600))),
                                      Text('$sel/$total', style: const TextStyle(fontSize: 11, color: AppColors.text3)),
                                      const SizedBox(width: 6),
                                      Icon(open ? Icons.expand_more : Icons.chevron_right, size: 20, color: AppColors.text3),
                                    ]),
                                  ),
                                ),
                                if (open)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 4, bottom: 6),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        for (final t in tabs) ...[
                                          Builder(builder: (_) {
                                            final tabKey = '${t['key']}';
                                            final tk = '$src:$tabKey';
                                            final cats = _visibleCats(t);
                                            final tabSel = temp.contains(tk);
                                            return Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                // 一级 tab 独占一行：整行可点，名称加粗，右侧显示勾选态
                                                SizedBox(
                                                  width: double.infinity,
                                                  child: InkWell(
                                                    key: ValueKey('agg-filter-tab-$src-$tabKey'),
                                                    borderRadius: BorderRadius.circular(8),
                                                    onTap: () => setSheet(() {
                                                      if (temp.contains(tk)) {
                                                        temp.remove(tk);
                                                      } else {
                                                        temp.removeWhere((f) => f.startsWith('$tk:'));
                                                        temp.add(tk);
                                                      }
                                                    }),
                                                    child: Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                                                      decoration: BoxDecoration(
                                                        color: tabSel ? AppColors.brand50 : Colors.transparent,
                                                        borderRadius: BorderRadius.circular(8),
                                                        border: Border.all(
                                                          color: tabSel ? AppColors.brand.withValues(alpha: .35) : AppColors.border.withValues(alpha: .55),
                                                        ),
                                                      ),
                                                      child: Row(
                                                        children: [
                                                          Expanded(
                                                            child: Text(
                                                              '${t['label'] ?? tabKey}',
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: TextStyle(
                                                                fontSize: 13.5,
                                                                fontWeight: FontWeight.w700,
                                                                color: tabSel ? AppColors.brand : AppColors.text,
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(width: 6),
                                                          Icon(
                                                            tabSel ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
                                                            size: 20,
                                                            color: tabSel ? AppColors.brand : AppColors.text3,
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                // 二级分类缩进展示（选二级不勾选父 tab）
                                                if (cats.isNotEmpty)
                                                  Padding(
                                                    padding: const EdgeInsets.only(top: 6, left: 18, bottom: 2),
                                                    child: Wrap(
                                                      spacing: 6,
                                                      runSpacing: 6,
                                                      children: [
                                                        for (final c in cats)
                                                          FilterChip(
                                                            key: ValueKey('agg-filter-cat-$src-$tabKey-${c['name']}'),
                                                            label: Text(c['name']!, style: const TextStyle(fontSize: 11)),
                                                            selected: temp.contains('$tk:${c['name']}'),
                                                            onSelected: (v) => setSheet(() {
                                                              final ck = '$tk:${c['name']}';
                                                              if (v) {
                                                                temp.remove(tk);
                                                                if (!temp.contains(ck)) temp.add(ck);
                                                              } else {
                                                                temp.remove(ck);
                                                              }
                                                            }),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                              ],
                                            );
                                          }),
                                          const SizedBox(height: 8),
                                        ],
                                      ],
                                    ),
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
                          setState(() {
                            if (_srcFilter != null) {
                              final p = '$_srcFilter:';
                              _filters = temp.where((f) => f.startsWith(p)).toList();
                            } else {
                              _filters = temp;
                            }
                          });
                          await _saveFilters();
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
    UiLayout.notifier.removeListener(_onLayoutChanged);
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
        _items.clear();
        _page = 1;
        _end = false;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final af = _activeFilters;
      final r = await MediaHubApi.instance.aggList(_apiKind, page: _page, size: 24, filters: af.isEmpty ? null : af);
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
        _reason = r.reason;
        _notice = r.noticeText;
        _fetching = r.fetching || r.reason == 'fetching';
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      final _msg = '$e'.contains('TimeoutException') ? reasonNotice('timeout') : reasonNotice('network');
      setState(() {
        _loading = false;
        _loadingMore = false;
        _failedMsg = _msg;
        if (reset) _failed = true;
      });
    }
  }

  SourceDef _sourceFor(MediaItem it) {
    final key = canonicalSrc(it.src);
    return findSource(key) ??
        SourceDef(
          key: key,
          name: it.sub.isNotEmpty ? it.sub.split(' · ').first : key,
          group: '其他',
          desc: '',
          layout: 'poster',
          ratio: widget.kind == 'images' ? 'image' : 'video',
          actions: const ['筛选', '收藏', '我的'],
          tabs: const [TabDef('new', '最新')],
        );
  }

  void _open(MediaItem it) {
    if (canonicalSrc(it.src) == '98t') {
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
    final isPost = widget.kind == 'posts';
    final layout = UiLayout.current;
    final cols = isPost ? layout.postColumns : (isImage ? layout.galleryColumns : layout.videoColumns);
    _gridCols = cols;
    final srcs = <String>[];
    for (final it in _items) { if (it.src.isNotEmpty && !srcs.contains(it.src)) srcs.add(it.src); }
    final activeFilters = _activeFilters;
    final shown = _srcFilter == null ? _items : _items.where((it) => it.src == _srcFilter).toList();
    final body = AppStatusBar(
      child: Scaffold(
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
            TopTabBar(
              keyPrefix: 'agg-src-tab',
              items: [
                TopTabItem('__all__', '全部来源', selected: _srcFilter == null),
                for (final key in srcs)
                  TopTabItem(key, findSource(key)?.name ?? key, selected: _srcFilter == key),
              ],
              onSelect: (key) => _setSourceFilter(key == '__all__' ? null : key),
              selectedCount: activeFilters.length,
              onFilter: _openFilters,
              filterKey: const ValueKey('agg-filter-btn'),
              filterBadgeKey: const ValueKey('agg-filter-badge'),
            ),
            if (!_filtersReady)
              const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator(minHeight: 2)),
            // 主要内容区（横向跟手切换由 HomeShell 的真实 PageView 承载）
            Expanded(
              child: _loading && _items.isEmpty
                  ? const Center(child: CupertinoActivityIndicator(radius: 14))
                  : _failed && _items.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_failedMsg.isNotEmpty ? _failedMsg : '聚合内容加载失败（服务连接异常）', style: const TextStyle(color: AppColors.text2), textAlign: TextAlign.center),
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
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                      _fetching || _reason == 'fetching'
                                          ? '正在从源站抓取…'
                                          : (_notice.isNotEmpty ? _notice : '暂时没有可聚合的内容'),
                                      style: const TextStyle(color: AppColors.text3),
                                      textAlign: TextAlign.center),
                                  if (_fetching || _notice.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    TextButton(
                                      onPressed: () => _load(reset: true),
                                      child: const Text('重试'),
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : RefreshIndicator(
                              color: AppColors.brand,
                              onRefresh: () => _load(reset: true),
                              // v5.0: 帖子 tab 改为 2 列网格（列数读服务端布局配置），与图文一致。
                              child: GridView.builder(
                                controller: _scroll,
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
                                itemCount: shown.length + (_loadingMore ? 1 : 0),
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: _gridCols,
                                  mainAxisSpacing: isImage || isPost ? 10 : 14,
                                  crossAxisSpacing: isImage || isPost ? 8 : 12,
                                  mainAxisExtent: mediaGridMainAxisExtent(
                                    context,
                                    columns: _gridCols,
                                    imageAspect: isImage || isPost ? 3 / 4 : 16 / 9,
                                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
                                    crossAxisSpacing: isImage || isPost ? 8 : 12,
                                    contentHeight: 66,
                                  ),
                                ),
                                itemBuilder: (_, i) {
                                  if (i >= shown.length) {
                                    return const Center(child: CupertinoActivityIndicator(radius: 12));
                                  }
                                  final it = shown[i];
                                  return MediaCard(
                                    key: ValueKey('post-card-${it.src}-${it.id}'),
                                    item: it,
                                    src: it.src,
                                    videoRatio: !(isImage || isPost),
                                    onTap: () => _open(it),
                                  );
                                },
                              ),
                            ),
            ),
          ],
        ),
      ),
      ),
    );
    return body;
  }
}
