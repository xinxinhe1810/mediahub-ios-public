import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import 'detail_page.dart';

/// 单源按 kind 聚合的列表页（v4.4）：AV 演员/片商/分类 chips 点进来。
/// kind 直接透传给 /api/s/list?src=&kind=（AV：actor/xxx、studio/xxx、cls/xxx）。
class KindItemsPage extends StatefulWidget {
  final String src;
  final String kind;
  final String title;
  const KindItemsPage({super.key, required this.src, required this.kind, required this.title});

  @override
  State<KindItemsPage> createState() => _KindItemsPageState();
}

class _KindItemsPageState extends State<KindItemsPage> {
  final _items = <MediaItem>[];
  final _scroll = ScrollController();
  int _page = 1;
  bool _loading = true;
  bool _loadingMore = false;
  bool _end = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (!_loading && !_loadingMore && !_end && _scroll.position.pixels > _scroll.position.maxScrollExtent - 400) {
        _load();
      }
    });
    UiLayout.notifier.addListener(_onLayoutChanged);
    UiLayout.ensureFresh();
    _load();
  }

  void _onLayoutChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UiLayout.notifier.removeListener(_onLayoutChanged);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loadingMore) return;
    setState(() {
      _loadingMore = _items.isNotEmpty;
      _failed = false;
    });
    try {
      final r = await MediaHubApi.instance.list(widget.src, widget.kind, page: _page);
      if (!mounted) return;
      setState(() {
        _items.addAll(r.items);
        _end = !r.hasMore || r.items.isEmpty;
        _page += 1;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _failed = _items.isEmpty;
        _end = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final src = findSource(widget.src);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: const [PrivacyEyeButton()],
      ),
      body: _loading && _items.isEmpty
          ? const Center(child: CupertinoActivityIndicator())
          : _failed
              ? Center(
                  child: TextButton(
                    onPressed: () {
                      setState(() {
                        _loading = true;
                        _page = 1;
                      });
                      _load();
                    },
                    child: const Text('加载失败，点击重试', style: TextStyle(color: AppColors.text3, fontSize: 12)),
                  ),
                )
              : _items.isEmpty
                  ? const Center(child: Text('暂时没有相关内容', style: TextStyle(color: AppColors.text3, fontSize: 12)))
                  : GridView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
                      itemCount: _items.length + (_loadingMore ? 1 : 0),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: UiLayout.current.videoColumns,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 12,
                        childAspectRatio: UiLayout.current.videoColumns == 1 ? 1.35 : (16 / 9) / 1.68,
                      ),
                      itemBuilder: (_, i) {
                        if (i >= _items.length) return const Center(child: CupertinoActivityIndicator(radius: 12));
                        final it = _items[i];
                        return MediaCard(
                          item: it,
                          src: it.src.isNotEmpty ? it.src : widget.src,
                          videoRatio: true,
                          onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                            builder: (_) => DetailPage(
                              source: src ??
                                  SourceDef(
                                    key: widget.src,
                                    name: widget.src,
                                    group: '本地',
                                    desc: '',
                                    layout: 'localav',
                                    ratio: 'video',
                                    actions: const [],
                                    tabs: const [TabDef('all', '全部')],
                                  ),
                              item: it,
                            ),
                          )),
                        );
                      },
                    ),
    );
  }
}
