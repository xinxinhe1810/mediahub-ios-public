import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import 'detail_page.dart';

void _openRowDetail(BuildContext context, String srcKey, String vid, String title) {
  if (srcKey.isEmpty || vid.isEmpty) return;
  final raw = srcKey == 't98' ? '98t' : srcKey;
  final src = findSource(raw) ?? SourceDef(key: raw, name: raw, group: '其他', desc: '', layout: 'poster', ratio: 'video', actions: const [], tabs: const [TabDef('new', '最新')]);
  final item = MediaItem(id: vid, title: title.isEmpty ? vid : title, cover: '', src: srcKey);
  Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: item)));
}

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  List<Map<String, dynamic>> _groups = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await MediaHubApi.instance.srcAll();
      final raw = d['groups'] is List ? d['groups'] as List : const [];
      if (!mounted) return;
      setState(() {
        _groups = raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> it, bool v) async {
    final key = '${it['key'] ?? ''}';
    if (key.isEmpty) return;
    try {
      await MediaHubApi.instance.toggleSrc(key, v);
      if (mounted) setState(() => it['enabled'] = v);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('切换失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('源站开关', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
              children: [
                for (final g in _groups) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
                    child: Text('${g['title'] ?? ''}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text3)),
                  ),
                  Container(
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
                    child: Column(
                      children: [
                        for (final it in (g['items'] is List ? g['items'] as List : const []).whereType<Map>().map((e) => e.cast<String, dynamic>())) ...[
                          SwitchListTile(
                            dense: true,
                            value: it['enabled'] != false,
                            activeColor: AppColors.brand,
                            title: Text('${it['name'] ?? it['key']}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            subtitle: Text('${it['desc'] ?? it['key']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                            onChanged: (v) => _toggle(it, v),
                          ),
                          const Divider(height: 1, color: Color(0xFFF0F4F2)),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}

class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await MediaHubApi.instance.plugins();
      if (mounted) setState(() { _items = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> it, bool v) async {
    final key = '${it['key'] ?? ''}';
    try {
      await MediaHubApi.instance.togglePlugin(key, v);
      if (mounted) setState(() => it['enabled'] = v);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('切换失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('插件与过滤', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
              itemCount: _items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (_, i) {
                final p = _items[i];
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${p['name'] ?? p['key']}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 3),
                            Text('${p['key']} · v${p['version'] ?? ''} · ${((p['capabilities'] is List) ? (p['capabilities'] as List).join('/') : '')}', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                          ],
                        ),
                      ),
                      Switch(value: p['enabled'] != false, activeColor: AppColors.brand, onChanged: (v) => _toggle(p, v)),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class JobsPage extends StatefulWidget {
  const JobsPage({super.key});

  @override
  State<JobsPage> createState() => _JobsPageState();
}

class _JobsPageState extends State<JobsPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  final Set<String> _open = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await MediaHubApi.instance.jobs();
      if (mounted) setState(() { _items = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _retry(Map<String, dynamic> g) async {
    try {
      await MediaHubApi.instance.jobsRetry(src: '${g['src']}', vid: '${g['vid']}');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已重新排队失败集')));
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('重试失败：$e')));
    }
  }

  Future<void> _del(Map<String, dynamic> g) async {
    final eps = g['eps'] is List ? g['eps'] as List : const [];
    final ids = eps.whereType<Map>().where((e) => e['status'] == 'done' && e['id'] is num).map((e) => (e['id'] as num).toInt()).toList();
    if (ids.isEmpty) return;
    try {
      await MediaHubApi.instance.jobsDelete(ids);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已删除 ${ids.length} 集本地文件')));
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('下载记录', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : Refresher(
              onRefresh: _load,
              child: _items.isEmpty
                  ? const Center(child: Text('还没有下载任务', style: TextStyle(color: AppColors.text3, fontSize: 12)))
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                      itemCount: _items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final r = _items[i];
                        final key = '${r['src']}/${r['vid']}';
                        final done = r['done'] ?? 0, total = r['total'] ?? '?', failed = r['failed'] ?? 0;
                        final eps = r['eps'] is List ? (r['eps'] as List).whereType<Map>().toList() : const <Map>[];
                        final open = _open.contains(key);
                        return Container(
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
                          child: Column(
                            children: [
                              InkWell(
                                onTap: () => setState(() { if (open) _open.remove(key); else _open.add(key); }),
                                child: Padding(
                                  padding: const EdgeInsets.all(13),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text('${r['title'] ?? r['vid']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.35)),
                                            const SizedBox(height: 5),
                                            Text('${r['src'] ?? ''} · 完成 $done/$total 集${failed != 0 ? ' · 失败 $failed' : ''}', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                                          ],
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () => _openRowDetail(context, '${r['src'] ?? ''}', '${r['vid'] ?? ''}', '${r['title'] ?? ''}'),
                                        child: const Text('详情', style: TextStyle(fontSize: 11)),
                                      ),
                                      Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: AppColors.text3),
                                    ],
                                  ),
                                ),
                              ),
                              if (open) ...[
                                const Divider(height: 1, color: Color(0xFFF0F4F2)),
                                for (final e in eps)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                                    child: Row(
                                      children: [
                                        Expanded(child: Text('第 ${e['ep'] ?? '?'} 集', style: const TextStyle(fontSize: 11))),
                                        Text('${e['status'] ?? ''}', style: TextStyle(fontSize: 10, color: e['status'] == 'failed' ? AppColors.danger : AppColors.text3)),
                                        if (e['status'] == 'failed' && e['id'] is num)
                                          TextButton(
                                            onPressed: () async {
                                              try {
                                                await MediaHubApi.instance.jobsRetry(ids: [(e['id'] as num).toInt()], force: true);
                                                _load();
                                              } catch (_) {}
                                            },
                                            child: const Text('重试', style: TextStyle(fontSize: 10)),
                                          ),
                                      ],
                                    ),
                                  ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                                  child: Row(
                                    children: [
                                      if ((failed as num) > 0)
                                        TextButton(onPressed: () => _retry(r), child: const Text('重试失败集', style: TextStyle(fontSize: 11))),
                                      if ((done as num) > 0)
                                        TextButton(onPressed: () => _del(r), child: const Text('删除本地文件', style: TextStyle(fontSize: 11, color: AppColors.danger))),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}

class Refresher extends StatelessWidget {
  final Future<void> Function() onRefresh;
  final Widget child;
  const Refresher({super.key, required this.onRefresh, required this.child});
  @override
  Widget build(BuildContext context) => RefreshIndicator(
        color: AppColors.brand,
        onRefresh: onRefresh,
        child: child is ListView ? child : ListView(children: [SizedBox(height: MediaQuery.of(context).size.height * .6, child: child)]),
      );
}

class SubsPage extends StatefulWidget {
  const SubsPage({super.key});

  @override
  State<SubsPage> createState() => _SubsPageState();
}

class _SubsPageState extends State<SubsPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await MediaHubApi.instance.subs();
      if (mounted) setState(() { _items = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _check() async {
    setState(() => _busy = true);
    try {
      final r = await MediaHubApi.instance.subCheck();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('检查完成：${r['checked'] ?? 0} 部，新集 ${r['new_eps'] ?? 0}，入队 ${r['jobs'] ?? 0}')));
      }
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('检查失败：$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(Map<String, dynamic> s) async {
    try {
      await MediaHubApi.instance.subRemove('${s['src']}', '${s['vid']}');
      if (mounted) setState(() => _items = _items.where((x) => !(x['src'] == s['src'] && x['vid'] == s['vid'])).toList());
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: const Text('订阅追更', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          TextButton(onPressed: _busy ? null : _check, child: const Text('检查新集')),
        ],
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : _items.isEmpty
              ? const Center(child: Text('还没有订阅', style: TextStyle(color: AppColors.text3, fontSize: 12)))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                  itemCount: _items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final s = _items[i];
                    return Container(
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${s['title'] ?? s['vid']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 5),
                                Text('${s['src'] ?? ''} · 共 ${s['total_eps'] ?? 0} 集 · 本地 ${s['local_eps'] ?? 0} · 待下 ${s['pending_eps'] ?? 0}', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () => _openRowDetail(context, '${s['src'] ?? ''}', '${s['vid'] ?? ''}', '${s['title'] ?? ''}'),
                            child: const Text('详情', style: TextStyle(fontSize: 11)),
                          ),
                          IconButton(onPressed: () => _remove(s), icon: const Icon(Icons.delete_outline_rounded, size: 20, color: AppColors.text3)),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}

class WashPage extends StatefulWidget {
  const WashPage({super.key});

  @override
  State<WashPage> createState() => _WashPageState();
}

class _WashPageState extends State<WashPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await MediaHubApi.instance.washList();
      if (mounted) setState(() { _items = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('洗版记录', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          TextButton(onPressed: () async { try { await MediaHubApi.instance.washScan(); if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('洗版扫描已启动'))); } catch (_) {} }, child: const Text('扫描')),
        ],
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
              itemCount: _items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (_, i) {
                final it = _items[i];
                return Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${it['code'] ?? it['id']} · ${it['actor'] ?? ''}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 4),
                            Text('${it['status'] ?? ''} · ${it['pct'] ?? 0}%', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () => _openRowDetail(context, '${it['src'] ?? 'av'}', '${it['vid'] ?? it['id'] ?? ''}', '${it['title'] ?? '${it['code'] ?? ''}'}'),
                        child: const Text('详情', style: TextStyle(fontSize: 11)),
                      ),
                      TextButton(
                        onPressed: () async {
                          try {
                            final r = await MediaHubApi.instance.washOne(int.tryParse('${it['id']}') ?? 0);
                            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(r['ok'] == true ? '已推送洗版下载' : '${r['msg'] ?? '无法洗版'}')));
                          } catch (_) {}
                        },
                        child: const Text('洗版', style: TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class FiltersPage extends StatefulWidget {
  const FiltersPage({super.key});

  @override
  State<FiltersPage> createState() => _FiltersPageState();
}

class _FiltersPageState extends State<FiltersPage> {
  List<Map<String, dynamic>> _items = const [];
  final _word = TextEditingController();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await MediaHubApi.instance.filters();
    if (mounted) setState(() { _items = list; _loading = false; });
  }

  Future<void> _add() async {
    final w = _word.text.trim();
    if (w.isEmpty) return;
    try {
      await MediaHubApi.instance.filterAdd({'pattern': w, 'kind': 'word', 'scope': '*', 'action': 'hide', 'note': ''});
      _word.clear();
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('添加失败：$e')));
    }
  }

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('过滤词管理', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _word,
                          decoration: InputDecoration(
                            hintText: '添加过滤关键词',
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
                      CupertinoButton(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8), color: AppColors.brand, borderRadius: BorderRadius.circular(12), onPressed: _add, child: const Text('添加', style: TextStyle(fontSize: 13))),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final r = _items[i];
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                        child: Row(
                          children: [
                            Expanded(child: Text('${r['pattern'] ?? r['word'] ?? r['text'] ?? r}', style: const TextStyle(fontSize: 13))),
                            Text('${r['scope'] ?? '*'}', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                            IconButton(
                              onPressed: () async {
                                final id = r['id'];
                                if (id is num) {
                                  await MediaHubApi.instance.filterRemove(id.toInt());
                                  _load();
                                }
                              },
                              icon: const Icon(Icons.delete_outline_rounded, size: 19, color: AppColors.text3),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

class LedgerPage extends StatefulWidget {
  const LedgerPage({super.key});

  @override
  State<LedgerPage> createState() => _LedgerPageState();
}

class _LedgerPageState extends State<LedgerPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    MediaHubApi.instance.coreLedger().then((v) {
      if (mounted) setState(() { _items = v; _loading = false; });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(backgroundColor: AppColors.bg, surfaceTintColor: Colors.transparent, title: const Text('账本', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : _items.isEmpty
              ? const Center(child: Text('暂无记录', style: TextStyle(color: AppColors.text3, fontSize: 12)))
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                  itemCount: _items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final r = _items[i];
                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(13), border: Border.all(color: AppColors.border)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${r['title'] ?? r['kind'] ?? r['id'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text('${r['status'] ?? ''} · ${r['owner'] ?? r['src'] ?? ''}', style: const TextStyle(fontSize: 10, color: AppColors.text2)),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}
