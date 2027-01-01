import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../services/client_resolver.dart';
import '../theme/tokens.dart';
import 'agg_list_page.dart';
import 'author_gallery_pages.dart';
import 'global_feed_page.dart';
import 'me_page.dart';
import 'search_page.dart';
import 'source_workspace.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const _tabCount = 5;
  int _tab = 0;
  List<SourceDef> _all = const [];
  List<String> _groups = const [];
  List<String> _recent = [];

  /// v5.8: 视频/图文/帖子（tab 1..3）用真实横向 PageView，跟手露出相邻分类真实内容。
  final PageController _pagerCtrl = PageController(initialPage: 0);
  bool _pagerSyncing = false;
  int _pagerAnimSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadRecent();
    _loadRemoteCatalog();
  }

  @override
  void dispose() {
    _pagerCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRecent() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final r = sp.getStringList('mh_recent_sources') ?? const [];
      if (r.isNotEmpty && mounted) setState(() => _recent = r.take(4).toList());
    } catch (_) {}
  }

  Future<void> _remember(String key) async {
    _recent.remove(key);
    _recent.insert(0, key);
    if (_recent.length > 4) _recent.removeLast();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList('mh_recent_sources', _recent);
    } catch (_) {}
  }

  Future<void> _loadRemoteCatalog() async {
    var list = <SourceDef>[];
    try {
      list = await MediaHubApi.instance.fetchUiSources();
    } catch (_) {}
    if (list.isEmpty) {
      // 接口不可用时用 /api/src/all 的 enabled 标记过滤内置表，避免把已关闭源（如 myf）露出来
      try {
        final d = await MediaHubApi.instance.srcAll();
        final enabled = <String>{};
        for (final g in (d['groups'] is List ? d['groups'] as List : const [])) {
          if (g is! Map) continue;
          for (final it in (g['items'] is List ? g['items'] as List : const [])) {
            if (it is Map && it['enabled'] == true) enabled.add('${it['key']}');
          }
        }
        if (enabled.isNotEmpty) list = sources.where((s) => enabled.contains(s.key)).toList();
      } catch (_) {}
    }
    if (list.isEmpty) list = sources.where((s) => s.key != 'myf').toList();
    if (!mounted) return;
    final groups = <String>[];
    for (final s in list) {
      if (!groups.contains(s.group)) groups.add(s.group);
    }
    setState(() {
      _all = list;
      _groups = groups;
    });
  }

  Future<void> _pickSource() async {
    if (_all.isEmpty) await _loadRemoteCatalog();
    if (!mounted || _all.isEmpty) return;
    final key = await showSourceSwitcher(
      context,
      currentKey: '',
      recentKeys: _recent,
      allSources: _all,
      groups: _groups,
    );
    if (key == null || key.isEmpty || !mounted) return;
    final next = _all.where((s) => s.key == key).firstOrNull;
    if (next == null) return;
    await _remember(key);
    if (next.key == 'gal') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const GalleryPage()));
      return;
    }
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => _SourceHostPage(
        source: next,
        allSources: _all,
        groups: _groups,
        recent: _recent,
      ),
    ));
  }

  void _openSearch() {
    Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const SearchPage()));
  }

  void _goTab(int i) {
    if (i < 0 || i >= _tabCount || i == _tab) return;
    if (i >= 1 && i <= 3) {
      setState(() => _tab = i);
      _animatePagerTo(i - 1);
      return;
    }
    setState(() => _tab = i);
  }

  void _animatePagerTo(int page) {
    final seq = ++_pagerAnimSeq;
    _pagerSyncing = true;
    void clear() {
      if (seq == _pagerAnimSeq) _pagerSyncing = false;
    }
    if (_pagerCtrl.hasClients) {
      final cur = _pagerCtrl.page?.round() ?? _pagerCtrl.initialPage;
      if (cur == page) {
        clear();
        return;
      }
      _pagerCtrl
          .animateToPage(page, duration: const Duration(milliseconds: 180), curve: Curves.easeOutCubic)
          .whenComplete(clear);
    } else {
      clear();
    }
    // 动画被手势打断时 TickerFuture 可能不结束，兜底复位同步标记。
    Future.delayed(const Duration(milliseconds: 320), clear);
  }

  /// PageView 跟手滑动结束：底部 tab 选中态同步到落点页（1..3）。
  void _onPagerChanged(int i) {
    if (_pagerSyncing) return;
    final t = i + 1;
    if (t < 1 || t > 3 || t == _tab) return;
    setState(() => _tab = t);
  }

  Widget _listPager() {
    return PageView(
      key: const ValueKey('home-list-pager'),
      controller: _pagerCtrl,
      allowImplicitScrolling: true,
      physics: const ClampingScrollPhysics(),
      dragStartBehavior: DragStartBehavior.down,
      onPageChanged: _onPagerChanged,
      children: [
        _KeepAlivePage(
          child: AggListPage(kind: 'videos', onOpenSources: _pickSource, onSearch: _openSearch),
        ),
        _KeepAlivePage(
          child: AggListPage(kind: 'images', onOpenSources: _pickSource, onSearch: _openSearch),
        ),
        _KeepAlivePage(
          child: AggListPage(kind: 'posts', onOpenSources: _pickSource, onSearch: _openSearch),
        ),
      ],
    );
  }

  int get _stackIndex => _tab == 0 ? 0 : (_tab == 4 ? 2 : 1);

  @override
  Widget build(BuildContext context) {
    return AppStatusBar(
      light: _tab == 0,
      child: Scaffold(
      // v5.8: 推荐流（tab 0）与「我的」（tab 4）不参与横滑；列表 1..3 用真实 PageView。
      body: IndexedStack(
        index: _stackIndex,
        children: [
          GlobalFeedPage(onOpenSources: _pickSource, onSearch: _openSearch, active: _tab == 0),
          _listPager(),
          const MePage(),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(
          color: AppColors.bg,
          border: Border(top: BorderSide(color: AppColors.border, width: 1)),
        ),
        child: BottomNavigationBar(
          currentIndex: _tab,
          onTap: (i) => _goTab(i),
          type: BottomNavigationBarType.fixed,
          backgroundColor: Colors.transparent,
          selectedItemColor: Theme.of(context).colorScheme.primary,
          unselectedItemColor: AppColors.text2,
          selectedFontSize: 11,
          unselectedFontSize: 11,
          elevation: 0,
          items: const [
            BottomNavigationBarItem(icon: Icon(Icons.home_outlined), label: '推荐'),
            BottomNavigationBarItem(icon: Icon(Icons.play_circle_outline), label: '视频'),
            BottomNavigationBarItem(icon: Icon(Icons.photo_library_outlined), label: '图文'),
            BottomNavigationBarItem(icon: Icon(Icons.forum_outlined), label: '帖子'),
            BottomNavigationBarItem(icon: Icon(Icons.person_outline), label: '我的'),
          ],
        ),
      ),
      ),
    );
  }
}

/// PageView 页保活：滑出缓存窗口后保留分类页状态（滚动位置/已加载分页）。
class _KeepAlivePage extends StatefulWidget {
  final Widget child;
  const _KeepAlivePage({required this.child});

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 从全站 tab 进入单源页（保留来源切换 Sheet）。
class _SourceHostPage extends StatefulWidget {
  final SourceDef source;
  final List<SourceDef> allSources;
  final List<String> groups;
  final List<String> recent;
  const _SourceHostPage({
    required this.source,
    required this.allSources,
    required this.groups,
    required this.recent,
  });

  @override
  State<_SourceHostPage> createState() => _SourceHostPageState();
}

class _SourceHostPageState extends State<_SourceHostPage> {
  late SourceDef _source;
  late List<String> _recent;

  @override
  void initState() {
    super.initState();
    _source = widget.source;
    _recent = [...widget.recent];
  }

  Future<void> _openSwitcher() async {
    final key = await showSourceSwitcher(
      context,
      currentKey: _source.key,
      recentKeys: _recent,
      allSources: widget.allSources,
      groups: widget.groups,
    );
    if (key == null || key.isEmpty || !mounted) return;
    final next = widget.allSources.where((s) => s.key == key).firstOrNull;
    if (next == null) return;
    setState(() {
      _source = next;
      _recent.remove(key);
      _recent.insert(0, key);
      if (_recent.length > 4) _recent.removeLast();
    });
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList('mh_recent_sources', _recent);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_source.key == 'gal') return const GalleryPage();
    return SourceWorkspace(
      key: ValueKey(_source.key),
      source: _source,
      onOpenSwitcher: _openSwitcher,
    );
  }
}

Future<String?> showSourceSwitcher(
  BuildContext context, {
  required String currentKey,
  required List<String> recentKeys,
  required List<SourceDef> allSources,
  required List<String> groups,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x70101816),
    builder: (ctx) => _SourceSwitchSheet(
      currentKey: currentKey,
      recentKeys: recentKeys,
      allSources: allSources,
      groups: groups,
    ),
  );
}

class _SourceSwitchSheet extends StatefulWidget {
  final String currentKey;
  final List<String> recentKeys;
  final List<SourceDef> allSources;
  final List<String> groups;
  const _SourceSwitchSheet({
    required this.currentKey,
    required this.recentKeys,
    required this.allSources,
    required this.groups,
  });

  @override
  State<_SourceSwitchSheet> createState() => _SourceSwitchSheetState();
}

class _SourceSwitchSheetState extends State<_SourceSwitchSheet> {
  String _query = '';
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final recent = widget.recentKeys
        .map((k) => widget.allSources.where((s) => s.key == k).firstOrNull)
        .whereType<SourceDef>()
        .toList();
    return DraggableScrollableSheet(
      initialChildSize: .82,
      minChildSize: .5,
      maxChildSize: .94,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          decoration: const BoxDecoration(
            color: AppColors.bg,
            borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xxl)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFC5D1CD),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
                child: Row(
                  children: [
                    const Text('切换来源', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: CupertinoSearchTextField(
                  controller: _controller,
                  placeholder: '搜索来源，例如「短剧」「98」',
                  onChanged: (v) => setState(() => _query = v),
                  style: const TextStyle(fontSize: 14),
                  backgroundColor: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                  children: [
                    if (q.isEmpty && recent.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.fromLTRB(4, 10, 0, 8),
                        child: Text('最近使用', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text3)),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final s in recent)
                            _recentChip(s, selected: s.key == widget.currentKey),
                        ],
                      ),
                    ],
                    for (final group in widget.groups) ...[
                      Builder(builder: (_) {
                        final list = widget.allSources
                            .where((s) => s.group == group)
                            .where((s) => q.isEmpty || '${s.name}${s.key}${s.desc}'.toLowerCase().contains(q))
                            .toList();
                        if (list.isEmpty) return const SizedBox.shrink();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 18, 0, 8),
                              child: Text(group, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text3)),
                            ),
                            GridView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: list.length,
                              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisSpacing: 8,
                                crossAxisSpacing: 8,
                                mainAxisExtent: 62,
                              ),
                              itemBuilder: (_, i) => _sourceTile(list[i]),
                            ),
                          ],
                        );
                      }),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text('切换后保留每个源上次的分类与滚动位置', style: TextStyle(fontSize: 11, color: AppColors.text3)),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消', style: TextStyle(color: AppColors.brand, fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _recentChip(SourceDef s, {bool selected = false}) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.pop(context, s.key),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.brand50 : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? AppColors.brand100 : AppColors.border),
        ),
        child: Text(
          s.name,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: selected ? AppColors.brand : AppColors.text),
        ),
      ),
    );
  }

  Widget _sourceTile(SourceDef s) {
    final selected = s.key == widget.currentKey;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => Navigator.pop(context, s.key),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? AppColors.brand50 : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? AppColors.brand100 : AppColors.border),
        ),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.brand50,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                s.name.substring(0, s.name.length.clamp(1, 2)),
                style: const TextStyle(color: AppColors.brand, fontSize: 11, fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
                    if (ClientResolver.instance.supports(s.key)) ...[
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(color: AppColors.brand50, borderRadius: BorderRadius.circular(4)),
                        child: const Text('直连', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: AppColors.brand, height: 1.2)),
                      ),
                    ],
                  ]),
                  const SizedBox(height: 2),
                  Text(s.desc, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AppColors.text3)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
