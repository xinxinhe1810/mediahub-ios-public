import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/local_dir.dart';
import '../models/models.dart';
import '../state/ui_memory.dart';
import '../theme/tokens.dart';
import '../widgets/feed_top_button.dart';
import '../widgets/feed_view.dart';
import '../widgets/glass_surface.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import 'board98_page.dart';
import 'author_gallery_pages.dart';
import 'detail_page.dart';
import 'dy_feed_page.dart';
import 'profile_page.dart';
import 'search_page.dart';
import 'tags_pages.dart';
import 'favorites_page.dart';
import 'more_pages.dart';
import '../services/source_cats.dart';
import '../services/ui_layout.dart';
import '../services/reason_text.dart';
import '../widgets/cat_bar.dart';
import '../widgets/top_tab_bar.dart';
import '../widgets/source_cat_bar.dart';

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
  List<LocalDir> _localDirs = [];
  List<String>? _navTabsOrder;
  Future<void>? _navLoading;

  /// v5.8: 列表模式下顶部一级 tab 用真实横向 PageView 承载。
  PageController? _pageCtrl;
  bool _pagerSyncing = false;
  int _pagerAnimSeq = 0;

  @override
  void initState() {
    super.initState();
    _tab = UiMemory.tab(widget.source.key) ?? _initialTab();
    if (!widget.source.tabs.any((t) => t.key == _tab)) _tab = _initialTab();
    if (widget.source.key == 'local') _loadLocalDirs();
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    if (!_isRecMode) {
      final idx = _topTabs.indexWhere((t) => t.key == _tab);
      _pageCtrl = PageController(initialPage: idx < 0 ? 0 : idx);
      _loadNavTabs();
    }
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    _pageCtrl?.dispose();
    super.dispose();
  }

  /// 解析后端 /api/nav/config 的 tabs[src] 顺序（列表默认 tab / 顶部 tab 排序用）。
  Future<void> _loadNavTabs() async {
    if (_navTabsOrder != null) return;
    _navLoading ??= () async {
      var order = <String>[];
      try {
        final cfg = await MediaHubApi.instance.fetchNavConfig();
        final raw = cfg['tabs'];
        if (raw is Map) {
          final list = raw[widget.source.key];
          if (list is List) {
            order = list.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();
          }
        }
      } catch (_) {}
      _navTabsOrder = order;
      if (mounted) setState(() {});
      _schedulePagerSync();
    }();
    await _navLoading;
  }

  /// tab 顺序变化后把 PageView 对齐到当前 tab，避免停在别的页。
  void _schedulePagerSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isRecMode) return;
      final want = _topTabs.indexWhere((t) => t.key == _tab);
      final ctrl = _pageCtrl;
      if (want < 0 || ctrl == null || !ctrl.hasClients) return;
      if ((ctrl.page?.round() ?? want) != want) {
        _pagerSyncing = true;
        ctrl.jumpToPage(want);
        _pagerSyncing = false;
      }
    });
  }

  Future<void> _loadLocalDirs() async {
    try {
      var dirs = await MediaHubApi.instance.localDirs();
      try {
        final cfg = await SourceCats.navCats('local', _tab);
        dirs = SourceCats.applyNavDirs(dirs, cfg.order, cfg.hidden);
      } catch (_) {}
      if (mounted) setState(() => _localDirs = dirs);
    } catch (_) {
      // 目录接口失败时仍可看全部本地短片
    }
  }

  String _initialTab() {
    // 有 inc 的源默认先看推荐/主分类；本地/最近入库仍在 tab 里可切。
    return widget.source.defaultTab;
  }

  /// 推荐 tab（rec/推荐 kind）；源站没有推荐页时为 null（底部不出现 推荐/列表 切换）。
  TabDef? get _recTab {
    for (final t in widget.source.tabs) {
      if (t.key == 'rec' || t.label == '推荐') return t;
    }
    return null;
  }

  /// 主列表 tab：后台 /api/nav/config tabs[src] 顺序里第一个非 rec
  /// （无配置用服务端 tabs 顺序第一个非 rec），不再做 prefer 猜测。
  TabDef? get _listTab {
    final rec = _recTab;
    for (final t in _orderedTabs) {
      if (t.key != rec?.key) return t;
    }
    return null;
  }

  List<TabDef> get _orderedTabs {
    final order = _navTabsOrder;
    if (order == null || order.isEmpty) return widget.source.tabs;
    final byKey = {for (final t in widget.source.tabs) t.key: t};
    final out = <TabDef>[];
    for (final k in order) {
      final hit = byKey.remove(k);
      if (hit != null) out.add(hit);
    }
    out.addAll(byKey.values);
    return out;
  }

  bool get _hasRecTabs => _recTab != null && _listTab != null;

  /// 推荐模式（当前 tab 是推荐）：不渲染顶部一级 tab / 二级分类条，也不请求分类。
  bool get _isRecMode => _hasRecTabs && _tab == _recTab!.key;

  bool _isRecKey(String key) {
    final rec = _recTab;
    return _hasRecTabs && rec != null && key == rec.key;
  }

  /// 顶部一级 tab 行：推荐模式为空；列表/其它模式显示除 rec 外的全部 tab
  /// （包含列表默认 tab，切到列表时该 tab 高亮）。
  List<TabDef> get _topTabs {
    if (_isRecMode) return const [];
    if (!_hasRecTabs) return _orderedTabs;
    final recKey = _recTab!.key;
    return _orderedTabs.where((t) => t.key != recKey).toList();
  }

  void _selectTab(String key) {
    if (key == _tab) return;
    final wasRec = _isRecMode;
    UiMemory.saveTab(widget.source.key, key);
    if (_isRecKey(key)) {
      // 切到推荐：列表 PageView 卸载，不渲染横滑容器。
      final old = _pageCtrl;
      _pageCtrl = null;
      setState(() => _tab = key);
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
      return;
    }
    if (wasRec) {
      // 推荐 → 列表：按当前 tab 新建 PageView controller，避免从别的页滑过来闪跳。
      final old = _pageCtrl;
      final idx = _topTabs.indexWhere((t) => t.key == key);
      _pageCtrl = PageController(initialPage: idx < 0 ? 0 : idx);
      setState(() => _tab = key);
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
      return;
    }
    // 列表 tab 之间点击切换：动画滚到目标页（不跳帧）。
    final idx = _topTabs.indexWhere((t) => t.key == key);
    setState(() => _tab = key);
    _animatePagerTo(idx);
  }

  void _animatePagerTo(int idx) {
    final ctrl = _pageCtrl;
    if (ctrl == null || idx < 0) return;
    final seq = ++_pagerAnimSeq;
    _pagerSyncing = true;
    void clear() {
      if (seq == _pagerAnimSeq) _pagerSyncing = false;
    }

    if (!ctrl.hasClients) {
      clear();
      return;
    }
    if ((ctrl.page?.round() ?? ctrl.initialPage) == idx) {
      clear();
      return;
    }
    ctrl
        .animateToPage(idx, duration: const Duration(milliseconds: 180), curve: Curves.easeOutCubic)
        .whenComplete(clear);
    // 手势打断动画时 TickerFuture 可能不结束，兜底复位同步标记。
    Future.delayed(const Duration(milliseconds: 320), clear);
  }

  /// PageView 跟手滑动落点：同步当前 tab（顶部选中态/二级分类跟随该页自身状态）。
  void _onPagerChanged(int i) {
    if (_pagerSyncing) return;
    final tabs = _topTabs;
    if (i < 0 || i >= tabs.length) return;
    final key = tabs[i].key;
    if (key == _tab) return;
    UiMemory.saveTab(widget.source.key, key);
    setState(() => _tab = key);
  }

  /// 底部「列表」入口：先拿后台 tabs 顺序再选默认列表 tab。
  /// 无推荐 tab 的源本就处于列表模式，点击保持当前 tab 不变。
  Future<void> _goList() async {
    if (!_hasRecTabs) return;
    await _loadNavTabs();
    if (!mounted) return;
    final t = _listTab;
    if (t != null) _selectTab(t.key);
  }

  /// 单源推荐流：推荐 tab 整屏竖向 feed（不再渲染 GridView）。
  /// 仅视频类源启用：cos 等图集源 ratio=image，其 rec 是相册列表，不能当视频流播。
  bool get _isRecFeed =>
      widget.source.isVideoRatio && widget.source.key != '98t' && _hasRecTabs && _tab == _recTab!.key;

  Widget _tabPage(SourceDef s, TabDef t, {required bool active, required bool recFeed}) {
    return _SourceTabPage(
      key: ValueKey('src-tab-${s.key}-${t.key}'),
      source: s,
      tab: t,
      isRec: _isRecKey(t.key),
      recFeed: recFeed,
      active: active,
      localDirs: _localDirs,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.source;
    if (s.key == '98t') return AppStatusBar(child: Board98Page(onOpenSwitcher: widget.onOpenSwitcher));
    final topTabs = _topTabs;
    final recMode = _isRecMode;
    // 推荐模式整屏铺满：视频/封面铺到屏幕边缘（状态栏/底栏背后），顶部控件与底部玻璃条悬浮在画面上。
    if (_isRecFeed) {
      return AppStatusBar(
        light: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: _tabPage(s, _recTab!, active: true, recFeed: true)),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: SafeArea(bottom: false, child: _topbar(s, dark: true)),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _bottomBar(s),
              ),
            ],
          ),
        ),
      );
    }
    return AppStatusBar(
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _topbar(s),
              if (topTabs.isNotEmpty) _tabs(s),
              Expanded(
                child: recMode
                    ? _tabPage(s, _recTab!, active: true, recFeed: false)
                    : _listPager(s, topTabs),
              ),
              _bottomBar(s),
            ],
          ),
        ),
      ),
    );
  }

  Widget _listPager(SourceDef s, List<TabDef> tabs) {
    final ctrl = _pageCtrl;
    if (ctrl == null || tabs.isEmpty) return const SizedBox.shrink();
    return PageView.builder(
      key: const ValueKey('source-list-pager'),
      controller: ctrl,
      allowImplicitScrolling: true,
      physics: const ClampingScrollPhysics(),
      dragStartBehavior: DragStartBehavior.down,
      itemCount: tabs.length,
      onPageChanged: _onPagerChanged,
      itemBuilder: (_, i) {
        final t = tabs[i];
        return _tabPage(s, t, active: t.key == _tab, recFeed: false);
      },
    );
  }

  Widget _topbar(SourceDef s, {bool dark = false}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 10, 0),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onOpenSwitcher,
            child: GlassContainer(
              borderRadius: BorderRadius.circular(14),
              color: dark ? const Color(0x66000000) : null,
              borderColor: dark ? const Color(0x22FFFFFF) : null,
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
                    constraints: const BoxConstraints(maxWidth: 84),
                    child: Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: dark ? Colors.white : null),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(Icons.keyboard_arrow_down_rounded, size: 17, color: dark ? Colors.white70 : AppColors.text2),
                ],
              ),
            ),
          ),
          const Spacer(),
          FeedTopButton(
            icon: Icons.tag_rounded,
            tooltip: '标签',
            dark: dark,
            onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => TagsPage(src: widget.source.key, title: widget.source.name))),
          ),
          FeedTopButton(
            key: const ValueKey('source-search-btn'),
            icon: Icons.search_rounded,
            tooltip: '搜索',
            dark: dark,
            onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const SearchPage())),
          ),
          PrivacyEyeButton(dark: dark, buttonKey: const ValueKey('source-eye-btn')),
        ],
      ),
    );
  }

  Widget _tabs(SourceDef s) {
    final tabs = _topTabs;
    return TopTabBar(
      keyPrefix: 'source-top-tab',
      items: [
        for (final t in tabs) TopTabItem(t.key, t.label, selected: t.key == _tab),
      ],
      onSelect: _selectTab,
    );
  }

  /// 底部统一玻璃条（v5.12）：所有源固定顺序
  /// 推荐（仅同时有推荐+列表的源显示）｜列表｜收藏｜我的；
  /// 短剧「追更」、图集「下载」不再占底栏（功能保留在详情页/收藏页/我的）。
  Widget _bottomBar(SourceDef s) {
    final items = <Widget>[];
    if (_hasRecTabs) {
      final rec = _recTab!;
      items.add(_bottomItem(
        key: const ValueKey('source-bottom-tab-rec'),
        icon: Icons.recommend_rounded,
        label: '推荐',
        selected: _tab == rec.key,
        onTap: () => _selectTab(rec.key),
      ));
    }
    final listSelected = _hasRecTabs ? _tab != _recTab!.key : true;
    items.add(_bottomItem(
      key: const ValueKey('source-bottom-tab-list'),
      icon: Icons.view_list_rounded,
      label: '列表',
      selected: listSelected,
      onTap: _goList,
    ));
    items.add(_bottomItem(
      key: const ValueKey('source-bottom-action-收藏'),
      icon: Icons.bookmark_border_rounded,
      label: '收藏',
      selected: false,
      onTap: () => _onAction('收藏'),
    ));
    items.add(_bottomItem(
      key: const ValueKey('source-bottom-action-我的'),
      icon: Icons.person_outline_rounded,
      label: '我的',
      selected: false,
      onTap: () => _onAction('我的'),
    ));
    if (items.isEmpty) return const SizedBox.shrink();
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Container(
        height: 60,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: .88),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0x14000000)),
          boxShadow: const [BoxShadow(color: Color(0x16081A16), blurRadius: 22, offset: Offset(0, 8))],
        ),
        child: Row(children: items),
      ),
    );
  }

  Widget _bottomItem({
    Key? key,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(
          height: 48,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: selected ? AppColors.brand : Colors.transparent,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 18, color: selected ? Colors.white : AppColors.text2),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? AppColors.brand : AppColors.text2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _onAction(String a) {
    if (a == '我的') {
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => ProfilePage(onServerChanged: () { if (mounted) setState(() {}); })));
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
      // 底部「下载」进入下载记录页（与 我的/更多 → 下载记录 同一页面，不另建副本）。
      Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const JobsPage()));
      return;
    }
  }
}

/// 单个一级 tab 的独立页面（v5.8）：列表/推荐数据、二级分类、滚动位置均按 tab 独立；
/// 由 PageView 懒建 + AutomaticKeepAlive 保留，相邻 tab 只预取第 1 页。
class _SourceTabPage extends StatefulWidget {
  final SourceDef source;
  final TabDef tab;
  final bool isRec;
  final bool recFeed;
  final bool active;
  final List<LocalDir> localDirs;

  const _SourceTabPage({
    super.key,
    required this.source,
    required this.tab,
    required this.isRec,
    required this.recFeed,
    required this.active,
    required this.localDirs,
  });

  @override
  State<_SourceTabPage> createState() => _SourceTabPageState();
}

class _SourceTabPageState extends State<_SourceTabPage> with AutomaticKeepAliveClientMixin {
  final _items = <MediaItem>[];
  late final ScrollController _scrollController;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _error = false;
  String _loadErrorMsg = '';
  String _listReason = '';
  String _listNotice = '';
  bool _listFetching = false;
  int _page = 1;
  int _requestId = 0;
  List<LocalDir> _localDirs = const [];
  String _lsCat = '';
  String _lsParentCat = '';
  List<SourceCat> _cats = const [];
  final Set<String> _selCats = {};
  int _catSeq = 0;
  bool _lsPref = false;
  bool _restoringScroll = false;
  bool _prefetched = false;
  bool _autoRetried = false;

  /// 单源推荐流底部玻璃条（高度 60 + 8 margin）占位，底部信息/进度条上移避免遮挡。
  static const double _recBottomInset = 78;

  @override
  bool get wantKeepAlive => true;

  String get _tabKey => widget.tab.key;

  @override
  void initState() {
    super.initState();
    _localDirs = widget.localDirs;
    _lsPref = widget.source.key == 'local' && _tabKey == 'rec';
    _prefetched = !widget.active;
    _scrollController = ScrollController(
      initialScrollOffset: widget.isRec ? 0 : UiMemory.scrollOf(widget.source.key, _tabKey),
    );
    _scrollController.addListener(_onScroll);
    _load(reset: true);
    if (!widget.isRec && widget.source.key != 'local') _loadCats();
  }

  @override
  void didUpdateWidget(covariant _SourceTabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.localDirs, widget.localDirs)) {
      _localDirs = widget.localDirs;
    }
    // 预取失败/无数据的相邻页，切到该页时自动重新加载一次，避免空白。
    if (widget.active && !oldWidget.active && !widget.isRec && !_autoRetried) {
      if (_error || (!_loading && _items.isEmpty)) {
        _autoRetried = true;
        _load(reset: true);
      }
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// 拉取当前源/当前 tab 的二级分类（失败/无则空，保持默认列表）。
  /// 推荐模式不渲染分类条也不请求分类。
  Future<void> _loadCats() async {
    if (widget.isRec) {
      _catSeq++;
      if (mounted) {
        setState(() {
          _cats = const [];
          _selCats.clear();
        });
      }
      return;
    }
    final seq = ++_catSeq;
    final cats = await SourceCats.fetch(widget.source.key, _tabKey);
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
    return _tabKey;
  }

  /// 请求用的 kind：dy 的推荐 tab 在服务端只认空 kind（Web 也发 kind=''），
  /// 发 'rec' 会拿到空列表导致源页默认一片空白。
  String get _requestKind {
    if (_listKind == 'rec' && widget.source.key == 'dy') return '';
    return _listKind;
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
    // v5.7: 二级分类统一多选（并集）；cats 带全部选中项，id 仍取第一个兼容旧后端。
    setState(() {
      _selCats
        ..clear()
        ..addAll(next);
    });
    // 分类切换归零（滚动位置记忆按 tab，分类切换仍回到顶部）
    UiMemory.saveScrollOf(widget.source.key, _tabKey, 0);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _load(reset: true);
  }

  void _onScroll() {
    if (_restoringScroll) return;
    if (!_loading) UiMemory.saveScrollOf(widget.source.key, _tabKey, _scrollController.offset);
    if (!_hasMore || _loading || _loadingMore) return;
    if (_scrollController.position.pixels > _scrollController.position.maxScrollExtent - 360) {
      _load(reset: false);
    }
  }

  /// 列表数据就绪后恢复该 tab 的记忆滚动位置（不重置到顶部）。
  void _scheduleScrollRestore() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.isRec || !_scrollController.hasClients) return;
      final want = UiMemory.scrollOf(widget.source.key, _tabKey);
      final max = _scrollController.position.maxScrollExtent;
      if ((_scrollController.offset - want).abs() > 0.5) {
        _restoringScroll = true;
        _scrollController.jumpTo(want.clamp(0.0, max));
        _restoringScroll = false;
      }
    });
  }

  Future<void> _load({bool reset = false}) async {
    final rid = ++_requestId;
    if (reset) {
      setState(() {
        _loading = true;
        _error = false;
        _loadErrorMsg = '';
        _listReason = '';
        _listNotice = '';
        _listFetching = false;
        _items.clear();
        _page = 1;
        _hasMore = true;
      });
    } else {
      if (_loadingMore) return;
      setState(() => _loadingMore = true);
    }
    try {
      // v5.6: 列表过滤 /api/taste/bans 里被屏蔽的条目（60s 缓存，key 用 canonicalSrc 归一）。
      final bans = await MediaHubApi.instance.tasteBans();
      if (!mounted || rid != _requestId) return;
      var page = _page;
      var skippedBanPages = 0;
      const maxBanSkipPages = 5;
      final addAll = <MediaItem>[];
      late ListResult finalRes;
      while (true) {
        var res = widget.source.key == 'local'
            ? await MediaHubApi.instance.localList(page: page, cat: _lsCat, pref: _lsPref)
            : await MediaHubApi.instance.list(widget.source.key, _requestKind, page: page, extra: _catQuery);
        // 推荐 tab 发 kind=rec 遇到空列表时，用服务端 Web 同款空 kind 再取一次（个别源只认空 kind）。
        if (res.items.isEmpty && page == 1 && _listKind == 'rec' && _requestKind != '') {
          final alt = await MediaHubApi.instance.list(widget.source.key, '', page: page, extra: _catQuery);
          if (alt.items.isNotEmpty) res = alt;
        }
        if (!mounted || rid != _requestId) return;
        final seen = <String>{..._items.map((e) => e.id), ...addAll.map((e) => e.id)};
        // 不少源（tx/hg/yg/hv/hjw/cos/av）的列表项不带 src：回填当前源 key，
        // 否则封面（dy 兜底）与收藏（src 为空）都会写错。
        final add = res.items
            .map((e) => e.src.isEmpty ? e.withSrc(widget.source.key) : e)
            .where((e) => !bans.contains('${canonicalSrc(e.src)}/${e.id}'))
            .where((e) => !seen.contains(e.id))
            .toList();
        finalRes = res;
        addAll.addAll(add);
        // 只有「整页条目都被 ban 屏蔽」才自动续拉下一页；重复项/源忽略分页时不续拉，防死循环。
        final allBanned = res.items.isNotEmpty &&
            res.items.every((e) => bans.contains('${canonicalSrc(e.src.isEmpty ? widget.source.key : e.src)}/${e.id}'));
        if (add.isEmpty && allBanned && res.hasMore && skippedBanPages < maxBanSkipPages) {
          // 非当前页的预取只拉第1页；切过去成为当前页后再自动续拉。
          if (_prefetched && !widget.active) break;
          page += 1;
          skippedBanPages += 1;
          continue;
        }
        break;
      }
      setState(() {
        _items.addAll(addAll);
        _hasMore = finalRes.hasMore;
        _page = page + 1;
        _loading = false;
        _loadingMore = false;
        _error = false;
        _listReason = finalRes.reason;
        _listNotice = finalRes.noticeText;
        _listFetching = finalRes.fetching || finalRes.reason == 'fetching';
      });
      if (reset) _scheduleScrollRestore();
      _maybeAutoRetryPrefetch();
    } catch (e) {
      if (!mounted || rid != _requestId) return;
      final _s = '$e';
      final _msg = _s.contains('TimeoutException') || _s.contains('timeout')
          ? reasonNotice('timeout')
          : (_s.contains('SocketException') || _s.contains('Connection') || _s.contains('ENETUNREACH'))
              ? reasonNotice('network')
              : '加载失败（服务连接异常），请稍后重试';
      setState(() {
        _loading = false;
        _loadingMore = false;
        _loadErrorMsg = _msg;
        // 加载下一页失败（例如海角个别分类回源超时）不要把已有列表清空成错误页
        if (_items.isEmpty) _error = true;
      });
      _maybeAutoRetryPrefetch();
    }
  }

  /// 预取时失败/无数据的页，若此刻已成为当前页，自动重载一次（每页最多一次）。
  void _maybeAutoRetryPrefetch() {
    if (!widget.active || !_prefetched || _autoRetried) return;
    if (!_error && !(!_loading && _items.isEmpty)) return;
    _autoRetried = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active) _load(reset: true);
    });
  }

  void _onFeedLoadMore() {
    if (!_hasMore || _loading || _loadingMore) return;
    _load(reset: false);
  }

  void _onFeedIndexChanged(int i) {
    UiMemory.saveFeedIndex(widget.source.key, _tabKey, i);
  }

  Future<void> _openRecDetail(MediaItem it) async {
    if (widget.source.key == 'hjw' && _tabKey == 'rank' && it.author.isNotEmpty) {
      await Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => AuthorPage(src: 'hjw', name: it.title, authorId: it.id),
      ));
      return;
    }
    await Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: widget.source, item: it),
    ));
  }

  void _open(MediaItem item) {
    if (widget.source.key == 'dy') {
      Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => DyFeedPage(
          source: widget.source,
          items: _items,
          initialIndex: _items.indexOf(item).clamp(0, _items.length - 1),
        ),
      ));
      return;
    }
    // 海角网「热门作者」榜返回的是作者卡（author 标记=1，id 是作者 id，不是视频 id）：
    // 点进去应看该作者的全部作品，按作品 id 调详情接口会得到空详情。
    if (widget.source.key == 'hjw' && _tabKey == 'rank' && item.author.isNotEmpty) {
      Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => AuthorPage(src: 'hjw', name: item.title, authorId: item.id),
      ));
      return;
    }
    Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: widget.source, item: item),
    ));
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = widget.source;
    if (widget.recFeed) return _recFeedBody(s);
    return Column(
      children: [
        if (!widget.isRec && s.key != 'local')
          SourceCatBar(
            cats: _cats,
            selected: _selCats,
            onChanged: _applyCats,
          ),
        if (!widget.isRec && s.key == 'local') _localCatBars(),
        Expanded(child: _body(s)),
      ],
    );
  }

  Widget _recFeedBody(SourceDef s) {
    if (_loading) return const Center(child: CupertinoActivityIndicator(radius: 14));
    if (_error) return _errorView();
    if (_items.isEmpty) {
      final _emptyMsg = _listFetching || _listReason == 'fetching'
          ? '正在从源站抓取…'
          : (_listNotice.isNotEmpty ? _listNotice : '这个源暂时没有内容');
      return Center(child: Text(_emptyMsg, style: const TextStyle(fontSize: 13, color: AppColors.text3)));
    }
    return FeedView(
      key: ValueKey('source-rec-feed-${s.key}-$_tabKey'),
      items: List<MediaItem>.of(_items),
      initialIndex: UiMemory.feedIndex(s.key, _tabKey),
      fallbackSrc: s.key,
      bottomInset: _recBottomInset,
      onLoadMore: _onFeedLoadMore,
      onIndexChanged: _onFeedIndexChanged,
      onOpenDetail: _openRecDetail,
    );
  }

  Widget _errorView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_rounded, size: 36, color: AppColors.text3),
          const SizedBox(height: 10),
          Text(_loadErrorMsg.isNotEmpty ? _loadErrorMsg : '加载失败（服务连接异常），请稍后重试', style: const TextStyle(fontSize: 13, color: AppColors.text2), textAlign: TextAlign.center),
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

  /// 本地短片分类条（v5.1）：复用 CatBar；第一行目录、选中目录后出第二行子目录，
  /// 父分组高亮不丢（用 _lsParentCat 独立记录，选二级不再让父目录行消失）。
  Widget _localCatBars() {
    if (_localDirs.isEmpty) return const SizedBox.shrink();
    final total = _localDirs.fold<int>(0, (a, b) => a + b.n);
    final parent = _localDirs.where((d) => d.cat == _lsParentCat).firstOrNull;
    Widget bar(List<CatBarItem> items, ValueChanged<String> onSelect, String prefix) => CatBar(
          keyPrefix: prefix,
          items: items,
          onSelect: onSelect,
        );
    String dirLabel(LocalDir d) {
      final n = d.name.trim().isNotEmpty ? d.name.trim() : d.cat.replaceFirst('av/', '');
      return '$n ${d.n}';
    }

    final rows = <Widget>[
      bar(
        [
          CatBarItem('__all__', '全部 $total', selected: _lsCat.isEmpty),
          for (final d in _localDirs)
            CatBarItem(d.cat, dirLabel(d), selected: _lsCat.isNotEmpty && _lsParentCat == d.cat),
        ],
        (key) {
          setState(() {
            if (key == '__all__') {
              _lsCat = '';
              _lsParentCat = '';
              _lsPref = _tabKey == 'rec';
            } else {
              _lsCat = key;
              _lsParentCat = key;
              _lsPref = true;
            }
          });
          if (_scrollController.hasClients) _scrollController.jumpTo(0);
          _load(reset: true);
        },
        'local-cat',
      ),
    ];
    if (parent != null && parent.kids.isNotEmpty) {
      final kidsTotal = parent.kids.fold<int>(0, (a, b) => a + b.n);
      rows.add(bar(
        [
          CatBarItem('${parent.cat}::all', '全部 $kidsTotal', selected: _lsCat == parent.cat),
          for (final k in parent.kids)
            CatBarItem(k.cat, dirLabel(k), selected: _lsCat == k.cat),
        ],
        (key) {
          setState(() {
            _lsParentCat = parent.cat;
            if (key == '${parent.cat}::all') {
              _lsCat = parent.cat;
              _lsPref = true;
            } else {
              _lsCat = key;
              _lsPref = false;
            }
          });
          if (_scrollController.hasClients) _scrollController.jumpTo(0);
          _load(reset: true);
        },
        'local-kid',
      ));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }

  Widget _body(SourceDef s) {
    if (_loading) {
      return const Center(child: CupertinoActivityIndicator(radius: 14));
    }
    if (_error) return _errorView();
    if (_items.isEmpty) {
      final _emptyMsg = _listFetching || _listReason == 'fetching'
          ? '正在从源站抓取…'
          : (_listNotice.isNotEmpty ? _listNotice : '这个源暂时没有内容');
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_emptyMsg,
                style: const TextStyle(fontSize: 13, color: AppColors.text3), textAlign: TextAlign.center),
            if (_listFetching || _listReason == 'fetching' || _listNotice.isNotEmpty) ...[
              const SizedBox(height: 10),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                onPressed: () => _load(reset: true),
                child: const Text('重试', style: TextStyle(fontSize: 13)),
              ),
            ],
          ],
        ),
      );
    }
    final _lmode = UiLayout.current.layoutFor(s.key, _tabKey);
    if (_lmode == 'text') {
      // v5.17: 服务端下发 mode=text：单列纯文字列表，不渲染图片、不用占位图
      return RefreshIndicator(
        color: AppColors.brand,
        onRefresh: () => _load(reset: true),
        child: ListView.separated(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
          itemCount: _items.length + (_loadingMore ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) {
            if (i >= _items.length) {
              return const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CupertinoActivityIndicator(radius: 12)),
              );
            }
            final it = _items[i];
            return Material(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                key: ValueKey('text-post-${it.id}'),
                borderRadius: BorderRadius.circular(12),
                onTap: () => _open(it),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        it.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, height: 1.35),
                      ),
                      if (it.author.isNotEmpty || it.desc.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          [
                            if (it.author.isNotEmpty) it.author,
                            if (it.desc.isNotEmpty) it.desc.replaceAll('\n', ' '),
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5, color: AppColors.text3, height: 1.35),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    }
    if (_lmode == 'single') {
      // v5.18: 服务端下发 mode=single：单列图文大卡片
      final aspect = s.ratio == 'image' ? 3 / 4 : 16 / 9;
      return RefreshIndicator(
        color: AppColors.brand,
        onRefresh: () => _load(reset: true),
        child: GridView.builder(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
          itemCount: _items.length + (_loadingMore ? 1 : 0),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 1,
            mainAxisSpacing: 14,
            mainAxisExtent: mediaGridMainAxisExtent(
              context,
              columns: 1,
              imageAspect: aspect,
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
              crossAxisSpacing: 12,
              contentHeight: 66,
            ),
          ),
          itemBuilder: (_, i) {
            if (i >= _items.length) {
              return const Center(child: CupertinoActivityIndicator(radius: 12));
            }
            final it = _items[i];
            return MediaCard(
              key: ValueKey('single-card-${it.id}'),
              item: it,
              src: s.key,
              videoRatio: aspect > 0.5,
              onTap: () => _open(it),
            );
          },
        ),
      );
    }
    if (s.isThreadLayout) {
      // v5.0: 帖子（98堂/海角/草榴等）改为 2 列网格，与图集/图文一致；列数读服务端下发配置。
      final layout = UiLayout.current;
      final _forceGrid = _lmode == 'grid16x9' || _lmode == 'grid3x4';
      final cols = _forceGrid ? 2 : layout.postColumns;
      final _posAspect = _lmode == 'grid16x9' ? 16 / 9 : 3 / 4;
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
            mainAxisExtent: mediaGridMainAxisExtent(
              context,
              columns: cols,
              imageAspect: _posAspect,
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
              crossAxisSpacing: 12,
              contentHeight: 66,
            ),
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
              videoRatio: _lmode == 'grid16x9',
              onTap: () => _open(it),
            );
          },
        ),
      );
    }
    // v4.2: 短剧类统一 3:4 竖封面，普通视频/电影列表保留 16:9
    var video = s.isVideoRatio && s.group != '短剧类';
    final layout = UiLayout.current;
    var cols = s.ratio == 'image' ? layout.galleryColumns : layout.videoColumns;
    if (_lmode == 'grid16x9') {
      cols = 2;
      video = true;
    } else if (_lmode == 'grid3x4') {
      cols = 2;
      video = false;
    }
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
          mainAxisExtent: mediaGridMainAxisExtent(
            context,
            columns: cols,
            imageAspect: video ? 16 / 9 : 3 / 4,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
            crossAxisSpacing: 10,
            contentHeight: 66,
          ),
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
}
