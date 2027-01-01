import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../widgets/media_card.dart';
import 'board98_page.dart';
import 'detail_page.dart';

class SearchPage extends StatefulWidget {
  final String initialSrc;
  const SearchPage({super.key, this.initialSrc = ''});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _query = TextEditingController();
  List<Map<String, dynamic>> _sources = const [];
  late String _src;
  List<MediaItem> _items = const [];
  bool _loading = false;
  String _err = '';
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _src = widget.initialSrc.isEmpty ? 'all' : widget.initialSrc;
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _loadSources();
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  List<Map<String, dynamic>> _normalizeSourceRows(List<Map<String, dynamic>> rows) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final x in rows) {
      if (x['enabled'] == false) continue;
      final rawKey = '${x['key'] ?? ''}'.trim();
      final key = canonicalSrc(rawKey);
      if (key.isEmpty || !seen.add(key)) continue;
      final name = '${x['name'] ?? ''}'.trim();
      out.add({'key': key, 'searchKey': rawKey.isEmpty ? key : rawKey, 'name': name.isEmpty ? key : name, 'enabled': true});
    }
    return out;
  }

  Future<void> _loadSources() async {
    // v5.6: 搜索源 = /api/s/ui 的启用源 ∩ /api/search/sources 的搜索能力清单，
    // 避免把 cos/dy/local/gal/av591 等不可搜索源塞进全站搜索并发拖慢；
    // 展示/选择 key 统一 canonicalSrc 归一（t98 → 98t），请求 /api/s/search 仍用搜索清单的原始 key。
    // 任一接口失败回退 searchSources 过滤 enabled。
    var s = <Map<String, dynamic>>[];
    try {
      final results = await Future.wait<dynamic>([
        MediaHubApi.instance.fetchUiSources(),
        MediaHubApi.instance.searchSources(),
      ]);
      final defs = results[0] as List<SourceDef>;
      final searchRows = (results[1] as List)
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      final searchNorm = _normalizeSourceRows(searchRows);
      final byCanon = {for (final m in searchNorm) '${m['key']}': m};
      final out = <Map<String, dynamic>>[];
      final seen = <String>{};
      for (final d in defs) {
        final key = canonicalSrc(d.key.trim());
        final hit = byCanon[key];
        if (key.isEmpty || hit == null || !seen.add(key)) continue;
        out.add({
          'key': key,
          'searchKey': '${hit['searchKey'] ?? key}',
          'name': d.name.isNotEmpty ? d.name : '${hit['name'] ?? key}',
          'enabled': true,
        });
      }
      s = out;
    } catch (_) {
      s = const [];
    }
    if (s.isEmpty) {
      try {
        final fallback = await MediaHubApi.instance.searchSources();
        s = _normalizeSourceRows(fallback);
      } catch (_) {
        s = const [];
      }
    }
    if (!mounted) return;
    setState(() {
      _sources = s;
      if (_src != 'all' && _sources.isNotEmpty && !_sources.any((x) => '${x['key']}' == _src)) {
        _src = '${_sources.first['key']}';
      }
    });
  }

  String _searchKeyFor(String src) {
    // 98堂：/api/s/search 用 98t 返回结果多一倍且带封面（t98 兼容别名只剩部分且无封面），
    // 展示 key 与请求 key 统一用 98t。
    if (src == '98t') return '98t';
    for (final x in _sources) {
      if ('${x['key']}' == src) {
        final k = '${x['searchKey'] ?? ''}'.trim();
        return k.isEmpty ? src : k;
      }
    }
    return src;
  }

  Future<void> _run() async {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _err = '';
      _items = const [];
    });
    try {
      List<MediaItem> rows;
      if (_src == 'all') {
        final keys = _sources.map((x) => '${x['key']}').where((k) => k.isNotEmpty).toList();
        final lists = await Future.wait(keys.map((k) async {
          try { return await MediaHubApi.instance.search(_searchKeyFor(k), q); } catch (_) { return <MediaItem>[]; }
        }));
        final seen = <String>{}; rows = [];
        for (var li = 0; li < lists.length; li++) {
          final k = keys[li];
          for (final raw in lists[li]) {
            final it = raw.src.isEmpty ? raw.withSrc(k) : raw;
            final id = '${it.src}:${it.id}';
            if (seen.add(id)) rows.add(it);
          }
        }
      } else {
        rows = await MediaHubApi.instance.search(_searchKeyFor(_src), q);
      }
      if (!mounted || seq != _seq) return;
      final bans = await MediaHubApi.instance.tasteBans();
      if (!mounted || seq != _seq) return;
      // 统一源 key：/api/search/sources 和 /api/s/search 对 98堂 用的是 t98，
      // 客户端/详情接口认的是 98t；否则 src 对不上导致详情/封面/路由全错。
      final normalized = <MediaItem>[];
      for (final r in rows) {
        final canon = canonicalSrc(r.src.isNotEmpty ? r.src : (_src == 'all' ? '' : _src));
        if (bans.contains('$canon/${r.id}')) continue;
        normalized.add(canon != r.src ? r.withSrc(canon) : r);
      }
      setState(() {
        _items = normalized;
        _loading = false;
        if (normalized.isEmpty) _err = '没搜到（源站可能限流，过会儿再试或换个源）';
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loading = false;
        _err = '搜索失败：$e';
      });
    }
  }

  SourceDef _sourceFor(MediaItem it) {
    final key = canonicalSrc(it.src.isNotEmpty ? it.src : (_src == 'all' ? '' : _src));
    return findSource(key) ??
        SourceDef(
          key: key,
          name: _src,
          group: '其他',
          desc: '',
          layout: 'poster',
          ratio: 'video',
          actions: const [],
          tabs: const [TabDef('new', '最新')],
        );
  }

  void _open(MediaItem it) {
    // 98堂搜索结果（src 已归一为 98t）是帖子，只能进 Thread98Page。
    if (canonicalSrc(it.src) == '98t' || it.type == 'article') {
      Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => Thread98Page(tid: it.id, title: it.title),
      ));
      return;
    }
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: _sourceFor(it), item: it),
    ));
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppStatusBar(
      child: Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 10, 4),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _query,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _run(),
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: '输入关键词搜索',
                        hintStyle: const TextStyle(fontSize: 13, color: AppColors.text3),
                        filled: true,
                        fillColor: Colors.white,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.brand)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    color: AppColors.brand,
                    borderRadius: BorderRadius.circular(12),
                    onPressed: _run,
                    child: const Text('搜索', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 38,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                scrollDirection: Axis.horizontal,
                itemCount: _sources.length + 1,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final key = i == 0 ? 'all' : '${_sources[i - 1]['key']}';
                  final on = key == _src;
                  return ChoiceChip(
                    label: Text(i == 0 ? '全站' : '${_sources[i - 1]['name'] ?? key}', style: TextStyle(fontSize: 11, color: on ? Colors.white : AppColors.text2)),
                    selected: on,
                    selectedColor: AppColors.brand,
                    backgroundColor: Colors.white,
                    side: BorderSide(color: on ? AppColors.brand : AppColors.border),
                    showCheckmark: false,
                    onSelected: (_) {
                      setState(() => _src = key);
                      if (_query.text.trim().isNotEmpty) _run();
                    },
                  );
                },
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator(radius: 14))
                  : _err.isNotEmpty
                      ? Center(child: Text(_err, style: const TextStyle(color: AppColors.text3, fontSize: 12)))
                      : _items.isEmpty
                          ? const Center(child: Text('输入关键词开始搜索', style: TextStyle(color: AppColors.text3, fontSize: 12)))
                          : GridView.builder(
                              padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                              itemCount: _items.length,
                              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: UiLayout.current.videoColumns,
                                mainAxisSpacing: 14,
                                crossAxisSpacing: 12,
                                mainAxisExtent: mediaGridMainAxisExtent(
                                  context,
                                  columns: UiLayout.current.videoColumns,
                                  imageAspect: 16 / 9,
                                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                                  crossAxisSpacing: 12,
                                  contentHeight: 66,
                                ),
                              ),
                              itemBuilder: (_, i) {
                                final it = _items[i];
                                return MediaCard(
                                  item: it,
                                  src: it.src.isNotEmpty ? canonicalSrc(it.src) : _src,
                                  videoRatio: true,
                                  onTap: () => _open(it),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
