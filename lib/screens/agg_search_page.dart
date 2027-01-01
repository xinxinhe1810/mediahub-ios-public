import 'dart:async';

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

class AggSearchPage extends StatefulWidget {
  const AggSearchPage({super.key});

  @override
  State<AggSearchPage> createState() => _AggSearchPageState();
}

class _AggSearchPageState extends State<AggSearchPage> {
  final _kw = TextEditingController();
  final _items = <MediaItem>[];
  final _picked = <String>{};
  final _names = <String, String>{};
  String _qid = '';
  int _rev = 0;
  Timer? _timer;
  bool _running = false;
  bool _done = false;
  int _elapsed = 0;
  String _err = '';
  Set<String> _bans = {};

  @override
  void initState() {
    super.initState();
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _loadSources();
    MediaHubApi.instance.tasteBans().then((v) {
      if (!mounted || v.isEmpty) return;
      setState(() {
        _bans = v;
        // bans 可能晚于首轮 poll 返回：回刷已渲染条目，避免已展示的屏蔽项残留
        _items.removeWhere((it) => v.contains('${it.src}/${it.id}'));
      });
    });
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadSources() async {
    try {
      final d = await MediaHubApi.instance.bridgeSources();
      final out = <Map<String, dynamic>>[];
      for (final k in ['plugins', 'native']) {
        if (d[k] is List) out.addAll((d[k] as List).whereType<Map>().map((e) => e.cast<String, dynamic>()));
      }
      if (!mounted) return;
      setState(() {
        for (final s in out) {
          final key = '${s['key'] ?? ''}';
          if (key.isEmpty) continue;
          _names[key] = '${s['name'] ?? key}';
          if (s['enabled'] != false) _picked.add(key);
        }
      });
    } catch (_) {}
  }

  Future<void> _search() async {
    final kw = _kw.text.trim();
    if (kw.isEmpty) return;
    _timer?.cancel();
    if (_qid.isNotEmpty) await MediaHubApi.instance.bridgeCancel(_qid);
    setState(() {
      _items.clear();
      _qid = '';
      _rev = 0;
      _done = false;
      _err = '';
      _running = true;
    });
    try {
      final s = await MediaHubApi.instance.bridgeStart(kw, _picked.toList());
      if (!mounted) return;
      if (s['error'] != null) {
        setState(() { _running = false; _err = '${s['error']}'; });
        return;
      }
      _qid = '${s['qid'] ?? ''}';
      _timer = Timer.periodic(const Duration(milliseconds: 700), (_) => _tick());
    } catch (e) {
      if (mounted) setState(() { _running = false; _err = '搜索失败：$e'; });
    }
  }

  Future<void> _tick() async {
    if (_qid.isEmpty) return;
    try {
      final d = await MediaHubApi.instance.bridgePoll(_qid, _rev);
      if (!mounted) return;
      final raw = d['items'] is List ? d['items'] as List : const [];
      final seen = _items.map((e) => '${e.src}/${e.id}').toSet();
      for (final x in raw.whereType<Map>()) {
        final j = x.cast<String, dynamic>();
        // 桥接搜索里 98堂 的 src 是 t98，归一成客户端 key 98t。
        final src = canonicalSrc('${j['src'] ?? ''}');
        final vid = '${j['vid'] ?? j['id'] ?? ''}';
        if (vid.isEmpty || !seen.add('$src/$vid')) continue;
        if (_bans.contains('$src/$vid')) continue;
        _items.add(MediaItem(
          id: vid,
          title: '${j['title'] ?? vid}',
          cover: '${j['cover'] ?? ''}',
          src: src,
          type: '${j['type'] ?? j['kind'] ?? ''}',
          author: '${j['author'] ?? ''}',
          sub: _names[src] ?? _names['${j['src'] ?? ''}'] ?? src,
        ));
      }
      _rev = (d['rev'] is num) ? (d['rev'] as num).toInt() : _rev;
      _elapsed = (d['elapsed_ms'] is num) ? (d['elapsed_ms'] as num).toInt() : _elapsed;
      final done = d['done'] == true;
      setState(() {
        _done = done;
        _running = !done;
      });
      if (done) _timer?.cancel();
    } catch (_) {}
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    _timer?.cancel();
    if (_qid.isNotEmpty) MediaHubApi.instance.bridgeCancel(_qid);
    _kw.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('聚合搜索', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _kw,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      hintText: '番号 / 标题 / 关键词',
                      hintStyle: const TextStyle(fontSize: 12, color: AppColors.text3),
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  color: AppColors.brand,
                  borderRadius: BorderRadius.circular(12),
                  onPressed: _running ? null : _search,
                  child: Text(_running ? '搜索中' : '搜索', style: const TextStyle(fontSize: 13)),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Row(
              children: [
                Text('已选 ${_picked.length} 个源', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                const SizedBox(width: 10),
                if (_qid.isNotEmpty) Text('${_items.length} 条 · ${(_elapsed / 1000).toStringAsFixed(1)}s${_done ? ' · 完成' : ''}', style: const TextStyle(fontSize: 10, color: AppColors.text2)),
              ],
            ),
          ),
          if (_err.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(_err, style: const TextStyle(color: AppColors.danger, fontSize: 12))),
          Expanded(
            child: _items.isEmpty
                ? Center(child: Text(_running ? '搜索中…' : '输入关键词，插件源与自建源并行搜索', style: const TextStyle(fontSize: 12, color: AppColors.text3)))
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                    itemCount: _items.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: UiLayout.current.videoColumns,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 12,
                      mainAxisExtent: mediaGridMainAxisExtent(
                        context,
                        columns: UiLayout.current.videoColumns,
                        imageAspect: 16 / 9,
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                        crossAxisSpacing: 12,
                        contentHeight: 66,
                      ),
                    ),
                    itemBuilder: (_, i) {
                      final it = _items[i];
                      final known = findSource(it.src);
                      // 桥接/插件源可能不在内置注册表（如 xxc），也必须能进详情，不能吞掉点击。
                      final src = known ??
                          SourceDef(
                            key: it.src,
                            name: _names[it.src] ?? it.src,
                            group: '其他',
                            desc: '',
                            layout: 'poster',
                            ratio: it.type == 'image' ? 'image' : 'video',
                            actions: const [],
                            tabs: const [TabDef('new', '最新')],
                          );
                      return MediaCard(
                        item: it,
                        src: it.src,
                        videoRatio: true,
                        onTap: () {
                          if (it.src == '98t') {
                            Navigator.of(context).push(CupertinoPageRoute(
                              builder: (_) => Thread98Page(tid: it.id, title: it.title),
                            ));
                            return;
                          }
                          Navigator.of(context).push(CupertinoPageRoute(
                            builder: (_) => DetailPage(source: src, item: it),
                          ));
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
