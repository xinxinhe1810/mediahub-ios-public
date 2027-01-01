import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/local_dir.dart';
import '../models/models.dart';
import '../state/ui_memory.dart';
import '../theme/tokens.dart';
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
  String _loadErrorMsg = '';
  String _listReason = '';
  String _listNotice = '';
  bool _listFetching = false;
  int _page = 1;
  int _requestId = 0;
  List<LocalDir> _localDirs = [];
  String _lsCat = '';
  String _lsParentCat = '';
  List<SourceCat> _cats = const [];
  final Set<String> _selCats = {};
  int _catSeq = 0;
  bool _lsPref = false;

  @override
  void initState() {
    super.initState();
    _tab = UiMemory.tab(widget.source.key) ?? _initialTab();
    if (!widget.source.tabs.any((t) => t.key == _tab)) _tab = _initialTab();
    _lsPref = widget.source.key == 'local' && _tab == 'rec';
    _scrollController = ScrollController(initialScrollOffset: UiMemory.scroll(widget.source.key));
    _scrollController.addListener(_onScroll);
    if (widget.source.key == 'local') _loadLocalDirs();
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _load(reset: true);
    if (widget.source.key != 'local') _loadCats();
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
    // v5.6: tx 等按 id 单选的源（catQuery 只带 picked.first）只允许单选，避免多选只生效第一个。
    var picked = next;
    if (widget.source.key == 'tx' && picked.length > 1) {
      final added = picked.difference(_selCats);
      picked = added.isNotEmpty ? {added.last} : {picked.last};
    }
    setState(() {
      _selCats
        ..clear()
        ..addAll(picked);
    });
    _load(reset: true);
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
        _listReason = finalRes.reason;
        _listNotice = finalRes.noticeText;
        _listFetching = finalRes.fetching || finalRes.reason == 'fetching';
      });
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

  /// 跟随拖动切换相邻一级 tab（-1 上一个 / +1 下一个）；只在顶部一级分类里切换。
  void _swipeTabDir(int dir) {
    final tabs = _topTabs;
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
      if (widget.source.key == 'local') {
        _lsCat = '';
        _lsParentCat = '';
        _lsPref = key == 'rec';
      }
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _load(reset: true);
    if (widget.source.key != 'local') _loadCats();
  }

  void _onFeedLoadMore() {
    if (!_hasMore || _loading || _loadingMore) return;
    _load(reset: false);
  }

  /// 单源推荐流：推荐 tab 整屏竖向 feed（不再渲染 GridView）。
  /// 仅视频类源启用：cos 等图集源 ratio=image，其 rec 是相册列表，不能当视频流播。
  bool get _isRecFeed => widget.source.isVideoRatio && widget.source.key != '98t' && _hasRecTabs && _tab == _recTab!.key;

  void _open(MediaItem item) {
    if (widget.source.key == 'dy') {
      Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => DyFeedPage(source: widget.source, items: _items, initialIndex: _items.indexOf(item).clamp(0, _items.length - 1)),
      ));
      return;
    }
    // 海角网「热门作者」榜返回的是作者卡（author 标记=1，id 是作者 id，不是视频 id）：
    // 点进去应看该作者的全部作品，按作品 id 调详情接口会得到空详情。
    if (widget.source.key == 'hjw' && _tab == 'rank' && item.author.isNotEmpty) {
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
    final s = widget.source;
    if (s.key == '98t') return AppStatusBar(child: Board98Page(onOpenSwitcher: widget.onOpenSwitcher));
    final topTabs = _topTabs;
    final topIdx = topTabs.indexWhere((t) => t.key == _tab);
    final canSwipeTabs = topIdx >= 0 && topTabs.length > 1;
    return AppStatusBar(
      child: Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _topbar(s),
            if (topTabs.isNotEmpty) _tabs(s),
            if (s.key != 'local')
              SourceCatBar(
                cats: _cats,
                selected: _selCats,
                singleSelect: s.key == 'tx',
                onChanged: _applyCats,
              ),
            if (s.key == 'local') _localCatBars(),
            Expanded(
              child: SwipeFollowPane(
                enabled: canSwipeTabs && !_isRecFeed,
                canSwipePrev: canSwipeTabs && topIdx > 0,
                canSwipeNext: canSwipeTabs && topIdx < topTabs.length - 1,
                onSwipe: canSwipeTabs ? _swipeTabDir : null,
                child: _mainBody(s),
              ),
            ),
            _bottomBar(s),
          ],
        ),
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
                    constraints: const BoxConstraints(maxWidth: 84),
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
    return CatBar(
      keyPrefix: 'source-top-tab',
      items: [
        for (final t in tabs) CatBarItem(t.key, t.label, selected: t.key == _tab),
      ],
      onSelect: _selectTab,
    );
  }

  /// 底部统一玻璃条（v5.1）：推荐、列表 + 源 actions（已过滤「筛选」）同层级，
  /// Expanded 均分，最多 5 项不出溢出；推荐/列表保留 source-bottom-tab-* key。
  Widget _bottomBar(SourceDef s) {
    final acts = s.actions.where((a) => a != '筛选').take(3).toList();
    final items = <Widget>[];
    if (_hasRecTabs) {
      final rec = _recTab!;
      final listTab = _listTab!;
      items.add(_bottomItem(
        key: const ValueKey('source-bottom-tab-rec'),
        icon: Icons.recommend_rounded,
        label: '推荐',
        selected: _tab == rec.key,
        onTap: () => _selectTab(rec.key),
      ));
      items.add(_bottomItem(
        key: const ValueKey('source-bottom-tab-list'),
        icon: Icons.view_list_rounded,
        label: '列表',
        selected: _tab == listTab.key,
        onTap: () => _selectTab(listTab.key),
      ));
    }
    const iconMap = {
      '收藏': Icons.bookmark_border_rounded,
      '我的': Icons.person_outline_rounded,
      '下载': Icons.download_outlined,
      '追更': Icons.notifications_none_rounded,
      '筛选': Icons.tune_rounded,
    };
    for (final a in acts) {
      if (items.length >= 5) break;
      items.add(_bottomItem(
        icon: iconMap[a] ?? Icons.circle_outlined,
        label: a,
        selected: false,
        onTap: () => _onAction(a),
      ));
    }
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

  Widget _mainBody(SourceDef s) {
    if (_isRecFeed) return _recFeedBody(s);
    return _body(s);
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
    return DyFeedPage(
      key: ValueKey('source-rec-feed-${s.key}'),
      source: s,
      items: _items,
      initialIndex: 0,
      embedded: true,
      onLoadMore: _onFeedLoadMore,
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
              _lsPref = _tab == 'rec';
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
    if (_error) {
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
            mainAxisExtent: mediaGridMainAxisExtent(
              context,
              columns: cols,
              imageAspect: 3 / 4,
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
