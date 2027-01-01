import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../services/ui_layout.dart';
import '../services/reason_text.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import 'detail_page.dart';

/// 目录条目（id t:/a:）跳转：t: → tag 分类列表；a: → actor/artist 列表。
/// 请求带 c=name（新后端约定）并同时带 id=name 兼容 cos/tx 既有按 id 取分类的逻辑。
String directoryListKind(String src, String id) {
  final s = findSource(src);
  if (id.startsWith('t:')) return 'tag';
  if (s != null) {
    if (s.tabs.any((t) => t.key == 'actor')) return 'actor';
    if (s.tabs.any((t) => t.key == 'artist')) return 'artist';
  }
  return src == 'cos' ? 'artist' : 'actor';
}

Future<void> openDirectoryEntry(BuildContext context, String src, MediaItem item) async {
  final name = item.id.length > 2 ? item.id.substring(2).trim() : '';
  if (name.isEmpty) return;
  final kind = directoryListKind(src, item.id);
  await Navigator.of(context).push(CupertinoPageRoute(
    builder: (_) => KindItemsPage(
      src: src,
      kind: kind,
      title: item.title.isNotEmpty ? item.title : name,
      extra: {'c': name, 'id': name},
    ),
  ));
}

/// 单源按 kind 聚合的列表页（v4.4）：AV 演员/片商/分类 chips 点进来。
/// kind 直接透传给 /api/s/list?src=&kind=（AV：actor/xxx、studio/xxx、cls/xxx）。
class KindItemsPage extends StatefulWidget {
  final String src;
  final String kind;
  final String title;
  /// 额外查询参数（如目录条目 t:/a: 跳转时的 c=name / id=name）。
  final Map<String, String> extra;
  const KindItemsPage({super.key, required this.src, required this.kind, required this.title, this.extra = const {}});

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
  String _reason = '';
  String _notice = '';
  bool _fetching = false;
  String _failedMsg = '';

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
      final r = await MediaHubApi.instance.list(widget.src, widget.kind, page: _page, extra: widget.extra);
      if (!mounted) return;
      setState(() {
        _items.addAll(r.items);
        _end = !r.hasMore || r.items.isEmpty;
        _page += 1;
        _loading = false;
        _loadingMore = false;
        _reason = r.reason;
        _notice = r.noticeText;
        _fetching = r.fetching || r.reason == 'fetching';
      });
    } catch (e) {
      if (!mounted) return;
      final _s = '$e';
      final _msg = _s.contains('TimeoutException') || _s.contains('timeout')
          ? reasonNotice('timeout')
          : (_s.contains('SocketException') || _s.contains('Connection') || _s.contains('ENETUNREACH'))
              ? reasonNotice('network')
              : '加载失败（服务连接异常），请稍后重试';
      setState(() {
        _loading = false;
        _loadingMore = false;
        _failedMsg = _msg;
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
                    child: Text(_failedMsg.isNotEmpty ? '$_failedMsg · 点击重试' : '加载失败，点击重试',
                        style: const TextStyle(color: AppColors.text3, fontSize: 12, height: 1.4),
                        textAlign: TextAlign.center),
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
                                  : (_notice.isNotEmpty ? _notice : '暂时没有相关内容'),
                              style: const TextStyle(color: AppColors.text3, fontSize: 12),
                              textAlign: TextAlign.center),
                          if (_fetching || _notice.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _loading = true;
                                  _page = 1;
                                });
                                _load();
                              },
                              child: const Text('重试', style: TextStyle(color: AppColors.text3, fontSize: 12)),
                            ),
                          ],
                        ],
                      ),
                    )
                  : GridView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
                      itemCount: _items.length + (_loadingMore ? 1 : 0),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: UiLayout.current.videoColumns,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 12,
                        mainAxisExtent: mediaGridMainAxisExtent(
                          context,
                          columns: UiLayout.current.videoColumns,
                          imageAspect: 16 / 9,
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 28),
                          crossAxisSpacing: 12,
                          contentHeight: 66,
                        ),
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
