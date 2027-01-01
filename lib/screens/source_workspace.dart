import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../models/local_dir.dart';
import '../models/models.dart';
import '../state/ui_memory.dart';
import '../theme/tokens.dart';
import '../widgets/glass_surface.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import 'board98_page.dart';
import 'detail_page.dart';
import 'dy_feed_page.dart';
import 'profile_page.dart';
import 'search_page.dart';
import 'tags_pages.dart';
import 'favorites_page.dart';
import 'more_pages.dart';
import '../services/source_cats.dart';
import '../services/ui_layout.dart';
import '../widgets/source_cat_bar.dart';
import '../widgets/swipe_follow_pane.dart';

/// 顶部一级分类 tab 的横滑目标：左滑下一个、右滑上一个，端点/低速返回 -1。
int sourceTabSwipeTarget(int count, int current, double velocity) {
  if (count < 2 || current < 0 || velocity.abs() <= 220) return -1;
  final next = velocity < 0 ? current + 1 : current - 1;
  return (next < 0 || next >= count) ? -1 : next;
}

class SourceWorkspace extends StatefulWidget {
  final SourceDef source;
  final VoidCallback onOpenSwitcher;
  const SourceWorkspace({super.key, required this.source, required this.onOpenSwitcher});

  @override
  State<SourceWorkspace> createState() => _SourceWorkspaceState();
}

class _SourceWorkspaceState extends State<SourceWorkspace> {
  late String _tab;
  final _items = <MediaItem>[];
  late final ScrollController _scrollController;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _error = false;
  int _page = 1;
  int _requestId = 0;
  List<LocalDir> _localDirs = [];
  String _lsCat = '';
  List<SourceCat> _cats = const [];
  final Set<String> _selCats = {};
  int _catSeq = 0;
  bool _lsPref = false;

  @override
  void initState() {
    super.initState();
    _tab = UiMemory.tab(widget.source.key) ?? _initialTab();
    if (!widget.source.tabs.any((t) => t.key == _tab)) _tab = _initialTab();
    _scrollController = ScrollController(initialScrollOffset: UiMemory.scroll(widget.source.key));
    _scrollController.addListener(_onScroll);
    if (widget.source.key == 'local') _loadLocalDirs();
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _load(reset: true);
    _loadCats();
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  /// 拉取当前源/当前 tab 的二级分类（失败/无则空，保持默认列表）。
  Future<void> _loadCats() async {
    final seq = ++_catSeq;
    final cats = await SourceCats.fetch(widget.source.key, _tab);
    if (!mounted || seq != _catSeq) return;
    setState(() {
      _cats = cats;
      _selCats.removeWhere((n) => !cats.any((c) => c.name == n));
    });
  }

  List<SourceCat> get _pickedCats => _cats.where((c) => _selCats.contains(c.name)).toList();

  /// AV 的二级分类直接作为 list kind；其他源保留原 tab kind。
  String get _listKind {
    if (widget.source.key == 'av' && _pickedCats.isNotEmpty) {
      final k = _pickedCats.first.listKind;
      if (k != null && k.isNotEmpty) return k;
    }
    return _tab;
  }

  /// 二级分类随列表请求携带的筛选参数：cats=多选名；id=单选主分类（tx 等源按 id 过滤）。
  Map<String, String> get _catQuery {
    final picked = _pickedCats;
    if (picked.isEmpty) return const {};
    final q = <String, String>{'cats': picked.map((e) => e.name).join(',')};
    if (widget.source.key != 'av') q['id'] = picked.first.name;
    return q;
  }

  void _applyCats(Set<String> next) {
    setState(() {
      _selCats
        ..clear()
        ..addAll(next);
    });
    _load(reset: true);
  }

  Future<void> _loadLocalDirs() async {
    try {
      final dirs = await MediaHubApi.instance.localDirs();
      if (mounted) setState(() => _localDirs = dirs);
    } catch (_) {
      // 目录接口失败时仍可看全部本地短片
    }
  }

  String _initialTab() {
    // 有 inc 的源默认先看推荐/主分类；本地/最近入库仍在 tab 里可切。
    return widget.source.defaultTab;
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    UiMemory.saveScroll(widget.source.key, _scrollController.offset);
    if (!_hasMore || _loading || _loadingMore) return;
    if (_scrollController.position.pixels > _scrollController.position.maxScrollExtent - 360) {
      _load(reset: false);
    }
  }

  Future<void> _load({bool reset = false}) async {
    final rid = ++_requestId;
    if (reset) {
      setState(() {
        _loading = true;
        _error = false;
        _items.clear();
        _page = 1;
        _hasMore = true;
      });
    } else {
      if (_loadingMore) return;
      setState(() => _loadingMore = true);
    }
    try {
      final res = widget.source.key == 'local'
          ? await MediaHubApi.instance.localList(page: _page, cat: _lsCat, pref: _lsPref)
          : await MediaHubApi.instance.list(widget.source.key, _listKind, page: _page, extra: _catQuery);
      if (!mounted || rid != _requestId) return;
      final seen = _items.map((e) => e.id).toSet();
      final add = res.items.where((e) => !seen.contains(e.id)).toList();
      setState(() {
        _items.addAll(add);
        _hasMore = res.hasMore && add.isNotEmpty;
        _page += 1;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || rid != _requestId) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        // 加载下一页失败（例如海角个别分类回源超时）不要把已有列表清空成错误页
        if (_items.isEmpty) _error = true;
      });
    }
  }

  /// 推荐 tab（rec/推荐 kind）；源站没有推荐页时为 null（底部不出现 推荐/列表 切换）。
  TabDef? get _recTab {
    for (final t in widget.source.tabs) {
      if (t.key == 'rec' || t.label == '推荐') return t;
    }
    return null;
  }

  /// 主列表 tab：优先 home / new / latest 等主列表 kind，其次第一个非推荐 tab。
  TabDef? get _listTab {
    final rec = _recTab;
    const prefer = ['home', 'new', 'latest', 'videos', 'rank', 'all'];
    TabDef? fallback;
    for (final key in prefer) {
      for (final t in widget.source.tabs) {
        if (t.key != rec?.key && t.key == key) return t;
      }
    }
    for (final t in widget.source.tabs) {
      if (t.key == rec?.key) continue;
      fallback ??= t;
    }
    return fallback;
  }

  bool get _hasRecTabs => _recTab != null && _listTab != null;

  /// 顶部一级 tab 行：有底部 推荐/列表 时只保留其它分类（推荐/主列表由底部入口承担）。
  List<TabDef> get _topTabs {
    if (!_hasRecTabs) return widget.source.tabs;
    final skip = {_recTab!.key, _listTab!.key};
    return widget.source.tabs.where((t) => !skip.contains(t.key)).toList();
  }

  /// 跟随拖动切换相邻一级 tab（-1 上一个 / +1 下一个）。
  void _swipeTabDir(int dir) {
    final tabs = widget.source.tabs;
    final i = tabs.indexWhere((t) => t.key == _tab);
    if (i < 0) return;
    final next = i + dir;
    if (next < 0 || next >= tabs.length) return;
    _selectTab(tabs[next].key);
  }

  void _selectTab(String key) {
    if (key == _tab) return;
    UiMemory.saveTab(widget.source.key, key);
    UiMemory.saveScroll(widget.source.key, 0);
    setState(() {
      _tab = key;
      _selCats.clear();
      _cats = const [];
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _load(reset: true);
    _loadCats();
  }

  void _open(MediaItem item) {
    if (widget.source.key == 'dy') {
      Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => DyFeedPage(source: widget.source, items: _items, initialIndex: _items.indexOf(item).clamp(0, _items.length - 1)),
      ));
      return;
    }
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: widget.source, item: item),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.source;
    if (s.key == '98t') return Board98Page(onOpenSwitcher: widget.onOpenSwitcher);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _topbar(s),
            if (_topTabs.isNotEmpty) _tabs(s),
            if (s.key != 'local') SourceCatBar(cats: _cats, selected: _selCats, onChanged: _applyCats),
            Expanded(
              child: SwipeFollowPane(
                canSwipePrev: widget.source.tabs.indexWhere((t) => t.key == _tab) > 0,
                canSwipeNext: widget.source.tabs.indexWhere((t) => t.key == _tab) < widget.source.tabs.length - 1,
                onSwipe: _swipeTabDir,
                child: _mainBody(s),
              ),
            ),
            if (_hasRecTabs) _bottomTabs(s),
            _bottomActions(s),
          ],
        ),
      ),
    );
  }

  Widget _topbar(SourceDef s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 10, 0),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onOpenSwitcher,
            child: GlassContainer(
              borderRadius: BorderRadius.circular(14),
              padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: AppColors.brand600, borderRadius: BorderRadius.circular(8)),
                    child: Text(
                      s.name.substring(0, s.name.length.clamp(1, 2)),
                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(width: 7),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 108),
                    child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 3),
                  const Icon(Icons.keyboard_arrow_down_rounded, size: 17, color: AppColors.text2),
                ],
              ),
            ),
          ),
          const Spacer(),
          GlassCircleButton(
            icon: Icons.tag_rounded,
            tooltip: '标签',
            onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => TagsPage(src: widget.source.key, title: widget.source.name))),
          ),
          GlassCircleButton(
            icon: Icons.search_rounded,
            tooltip: '搜索',
            onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const SearchPage())),
          ),
          const PrivacyEyeButton(),
        ],
      ),
    );
  }

  Widget _roundButton(IconData icon, VoidCallback onTap) {
    return InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .82),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x14000000)),
        ),
        child: Icon(icon, size: 19, color: AppColors.text),
      ),
    );
  }

  Widget _tabs(SourceDef s) {
    final tabs = _topTabs;
    return SizedBox(
      height: 42,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        scrollDirection: Axis.horizontal,
        itemCount: tabs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 18),
        itemBuilder: (_, i) {
          final t = tabs[i];
          final on = t.key == _tab;
          return InkWell(
            onTap: () => _selectTab(t.key),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  t.label,
                  style: TextStyle(fontSize: 13, color: on ? AppColors.text : AppColors.text3, fontWeight: on ? FontWeight.w700 : FontWeight.w500),
                ),
                const SizedBox(height: 5),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: on ? 18 : 0,
                  height: 3,
                  decoration: BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(99)),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 底部「推荐 / 列表」两个一级入口（v4.9）：推荐＝源站 rec/推荐 kind；列表＝主列表 kind。
  Widget _bottomTabs(SourceDef s) {
    final rec = _recTab!;
    final listTab = _listTab!;
    final onRec = _tab == rec.key;
    Widget seg(String label, bool on, VoidCallback onTap, Key key) {
      return Expanded(
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Container(
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? AppColors.brand100 : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                color: on ? AppColors.accent : AppColors.text2,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: GlassContainer(
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            seg('推荐', onRec, () => _selectTab(rec.key), const ValueKey('source-bottom-tab-rec')),
            seg('列表', !onRec, () => _selectTab(listTab.key), const ValueKey('source-bottom-tab-list')),
          ],
        ),
      ),
    );
  }

  Widget _mainBody(SourceDef s) {
    if (s.key == 'local' && _localDirs.isNotEmpty) {
      final sel = _localDirs.where((d) => d.cat == _lsCat).firstOrNull;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
              children: [
                _dirChip('全部 ${_localDirs.fold<int>(0, (a, b) => a + b.n)}', '', _lsCat == ''),
                for (final d in _localDirs)
                  _dirChip('${d.cat.replaceFirst('av/', '')} ${d.n}', d.cat, _lsCat == d.cat, pref: true),
              ],
            ),
          ),
          if (sel != null && sel.kids.isNotEmpty)
            SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                children: [
                  _dirChip('全部 ${sel.kids.fold<int>(0, (a, b) => a + b.n)}', sel.cat, _lsCat == sel.cat, pref: true),
                  for (final k in sel.kids.take(30))
                    _dirChip('${k.name.length > 10 ? '${k.name.substring(0, 10)}…' : k.name} ${k.n}', k.cat, _lsCat == k.cat),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 8, 15, 0),
            child: Text(
              '当前：${_lsCat.isEmpty ? '全部' : _lsCat.replaceFirst('av/', '').replaceAll('/', ' / ')} · ${_items.length} 个视频',
              style: const TextStyle(fontSize: 10, color: AppColors.text3),
            ),
          ),
          Expanded(child: _body(s)),
        ],
      );
    }
    return _body(s);
  }

  Widget _dirChip(String label, String cat, bool on, {bool pref = false}) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(99),
        onTap: () {
          setState(() {
            _lsCat = cat;
            _lsPref = pref;
          });
          if (_scrollController.hasClients) _scrollController.jumpTo(0);
          _load(reset: true);
        },
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? AppColors.brand : Colors.white,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: on ? AppColors.brand : AppColors.border),
          ),
          child: Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: on ? Colors.white : AppColors.text2)),
        ),
      ),
    );
  }

  Widget _body(SourceDef s) {
    if (_loading) {
      return const Center(child: CupertinoActivityIndicator(radius: 14));
    }
    if (_error) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 36, color: AppColors.text3),
            const SizedBox(height: 10),
            const Text('加载失败，请检查 MediaHub 服务', style: TextStyle(fontSize: 13, color: AppColors.text2)),
            const SizedBox(height: 12),
            CupertinoButton.filled(
              onPressed: () => _load(reset: true),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              color: AppColors.brand,
              child: const Text('重试', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return const Center(child: Text('这个源暂时没有数据', style: TextStyle(fontSize: 13, color: AppColors.text3)));
    }
    if (s.isThreadLayout) {
      // v5.0: 帖子（98堂/海角/草榴等）改为 2 列网格，与图集/图文一致；列数读服务端下发配置。
      final layout = UiLayout.current;
      final cols = layout.postColumns;
      return RefreshIndicator(
        color: AppColors.brand,
        onRefresh: () => _load(reset: true),
        child: GridView.builder(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
          itemCount: _items.length + (_loadingMore ? 1 : 0),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: 14,
            crossAxisSpacing: 12,
            childAspectRatio: cols == 1 ? .68 : .60,
          ),
          itemBuilder: (_, i) {
            if (i >= _items.length) {
              return const Center(child: CupertinoActivityIndicator(radius: 12));
            }
            final it = _items[i];
            return MediaCard(
              key: ValueKey('post-card-${it.id}'),
              item: it,
              src: s.key,
              videoRatio: false,
              onTap: () => _open(it),
            );
          },
        ),
      );
    }
    // v4.2: 短剧类统一 3:4 竖封面，普通视频/电影列表保留 16:9
    final video = s.isVideoRatio && s.group != '短剧类';
    final layout = UiLayout.current;
    final cols = s.ratio == 'image' ? layout.galleryColumns : layout.videoColumns;
    return RefreshIndicator(
      color: AppColors.brand,
      onRefresh: () => _load(reset: true),
      child: GridView.builder(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
        itemCount: _items.length + (_loadingMore ? 1 : 0),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          mainAxisSpacing: 14,
          crossAxisSpacing: 10,
          childAspectRatio: cols == 1 ? (video ? 1.35 : .68) : (video ? 1.04 : .60),
        ),
        itemBuilder: (_, i) {
          if (i >= _items.length) {
            return const Center(child: CupertinoActivityIndicator());
          }
          final it = _items[i];
          return MediaCard(item: it, src: s.key, videoRatio: video, onTap: () => _open(it));
        },
      ),
    );
  }

  Widget _bottomActions(SourceDef s) {
    final acts = s.actions.where((a) => a != '筛选').toList();
    final _iconMap = {
      '收藏': Icons.bookmark_border_rounded,
      '我的': Icons.person_outline_rounded,
      '下载': Icons.download_outlined,
      '筛选': Icons.tune_rounded,
    };
    final icons = [for (final a in acts) _iconMap[a] ?? Icons.circle_outlined];
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Container(
        height: 58,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .86),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0x14000000)),
          boxShadow: const [BoxShadow(color: Color(0x16081A16), blurRadius: 22, offset: Offset(0, 8))],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            for (var i = 0; i < acts.length && i < 3; i++)
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _onAction(i < 3 ? acts[i] : ''),
                child: SizedBox(
                  width: 76,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: i == 0 ? 32 : 26,
                        height: i == 0 ? 32 : 26,
                        decoration: BoxDecoration(
                          color: i == 0 ? AppColors.brand : Colors.transparent,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(icons[i], size: i == 0 ? 17 : 18, color: i == 0 ? Colors.white : AppColors.text2),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        i < 3 ? acts[i] : '',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: i == 0 ? AppColors.brand : AppColors.text2),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _onAction(String a) {
    if (a == '我的') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => ProfilePage(onServerChanged: () { if (mounted) _load(reset: true); })));
      return;
    }
    if (a == '收藏') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const FavoritesPage()));
      return;
    }
    if (a == '追更') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const SubsPage()));
      return;
    }
    if (a == '下载') {
      _showSnack('该源下载请在详情页操作');
      return;
    }
  }

  void _showSnack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 12)),
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xF012201C),
      duration: const Duration(milliseconds: 1400),
    ));
  }
}
