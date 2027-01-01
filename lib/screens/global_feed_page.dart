import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../models/models.dart';
import '../player/mh_video.dart';
import '../theme/tokens.dart';
import '../widgets/feed_top_button.dart';
import '../widgets/feed_view.dart';
import '../widgets/privacy_eye.dart';

export '../widgets/feed_view.dart'
    show FeedBottomControls, FeedGestures, feedFallbackPlayUrl, galleryItemHint, unplayableDetailHint;

/// 全站推荐流（对齐 Web /feed）：纵向 PageView、分页、按源/主题混排。
class GlobalFeedPage extends StatefulWidget {
  final VoidCallback? onOpenSources;
  final VoidCallback? onSearch;
  /// 当前是否处于可见底栏 tab（IndexedStack 里其它 tab 会保活，需显式暂停）。
  final bool active;
  /// 预取窗：当前条之后预解析 playInfo 的条数（v4.3）。
  static const int prefetchWindow = 3;

  /// 测试注入/观测（转发到共享 FeedView）。
  static MhVideoController Function(String url, Map<String, String> headers)? get debugControllerFactory =>
      FeedView.debugControllerFactory;
  static set debugControllerFactory(MhVideoController Function(String url, Map<String, String> headers)? v) =>
      FeedView.debugControllerFactory = v;
  @visibleForTesting
  static int get debugPreloadAlive => FeedView.debugPreloadAlive;
  @visibleForTesting
  static set debugPreloadAlive(int v) => FeedView.debugPreloadAlive = v;
  @visibleForTesting
  static int get debugPreloadPeak => FeedView.debugPreloadPeak;
  @visibleForTesting
  static set debugPreloadPeak(int v) => FeedView.debugPreloadPeak = v;

  const GlobalFeedPage({super.key, this.onOpenSources, this.onSearch, this.active = true});

  @override
  State<GlobalFeedPage> createState() => _GlobalFeedPageState();
}

class _GlobalFeedPageState extends State<GlobalFeedPage> {
  final _items = <MediaItem>[];
  int _page = 1;
  bool _initialLoading = true;
  bool _loadingMore = false;
  bool _end = false;
  bool _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (_loadingMore || _end) return;
    final seq = ++_seq;
    if (reset) {
      setState(() {
        _initialLoading = true;
        _failed = false;
        _items.clear();
        _page = 1;
        _end = false;
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final r = await MediaHubApi.instance.recFeed(page: _page, size: 20);
      if (!mounted || seq != _seq) return;
      final seen = _items.map((e) => '${e.src}/${e.id}').toSet();
      final add = <MediaItem>[];
      for (final it in r.items) {
        final k = '${it.src}/${it.id}';
        if (seen.add(k)) add.add(it);
      }
      setState(() {
        _items.addAll(add);
        _initialLoading = false;
        _loadingMore = false;
        _end = r.items.isEmpty || add.isEmpty;
        _page += 1;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _initialLoading = false;
        _loadingMore = false;
        if (reset) _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scaffold = Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (_initialLoading)
            const Center(child: CupertinoActivityIndicator(radius: 16, color: Colors.white))
          else if (_failed && _items.isEmpty)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('推荐流加载失败', style: TextStyle(color: Colors.white70, fontSize: 13)),
                  const SizedBox(height: 10),
                  CupertinoButton(
                    color: AppColors.brand,
                    onPressed: () => _load(reset: true),
                    child: const Text('重试', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            )
          else if (_items.isEmpty)
            const Center(child: Text('暂时没有推荐内容', style: TextStyle(color: Colors.white70)))
          else
            Positioned.fill(
              child: FeedView(
                key: const ValueKey('global-feed-view'),
                items: _items,
                active: widget.active,
                onLoadMore: _load,
              ),
            ),
          if (_loadingMore)
            const Positioned(
              right: 14,
              bottom: 96,
              child: CupertinoActivityIndicator(radius: 10, color: Colors.white70),
            ),
          // 顶部：来源 + 眼睛 + 搜索（搜索/眼睛共用 FeedTopButton 44 圆形）
          Positioned(
            left: 10,
            right: 10,
            top: MediaQuery.of(context).padding.top + 6,
            child: Row(
              children: [
                _sourceBtn(Icons.layers_outlined, '来源', widget.onOpenSources),
                const Spacer(),
                const PrivacyEyeButton(dark: true, buttonKey: ValueKey('feed-eye-btn')),
                const SizedBox(width: 6),
                FeedTopButton(
                  key: const ValueKey('feed-search-btn'),
                  icon: Icons.search_rounded,
                  tooltip: '搜索',
                  dark: true,
                  onTap: widget.onSearch,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return AppStatusBar(light: true, child: scaffold);
  }

  Widget _sourceBtn(IconData icon, String label, VoidCallback? onTap) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 9 : 11, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0x66000000),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0x22FFFFFF)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 18),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
            ],
          ],
        ),
      ),
    );
  }
}
