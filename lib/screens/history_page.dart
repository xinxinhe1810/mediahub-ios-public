import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/history_item.dart';
import '../models/models.dart';
import '../theme/tokens.dart';
import '../widgets/route_image.dart';
import 'detail_page.dart';

/// 观看记录：GET /api/history，卡片列表；点条目进详情；右上「清空」。
class HistoryPage extends StatefulWidget {
  /// 测试注入当前时间（相对时间展示）。
  final DateTime Function()? clock;
  const HistoryPage({super.key, this.clock});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<HistoryItem> _items = const [];
  bool _loading = true;
  bool _clearing = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await MediaHubApi.instance.historyPage(limit: 200, offset: 0);
      final raw = d['items'] is List ? d['items'] as List : const [];
      final items = raw
          .whereType<Map>()
          .map((e) => HistoryItem.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.src.isNotEmpty && e.id.isNotEmpty)
          .toList();
      if (mounted) {
        setState(() {
          _items = items;
          _loading = false;
          _error = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = _items.isEmpty;
        });
      }
    }
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空观看记录', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: const Text('确定清空全部观看记录吗？此操作不可恢复。', style: TextStyle(fontSize: 12, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清空')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    try {
      await MediaHubApi.instance.historyClear();
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('已清空观看记录'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(milliseconds: 1200),
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('清空失败，请稍后重试'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(milliseconds: 1400),
        ));
      }
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _open(HistoryItem it) async {
    final rawSrc = it.src == 't98' ? '98t' : it.src;
    final src = findSource(rawSrc) ??
        SourceDef(
          key: rawSrc,
          name: rawSrc,
          group: '其他',
          desc: '',
          layout: 'poster',
          ratio: 'video',
          actions: const [],
          tabs: const [TabDef('new', '最新')],
        );
    final item = MediaItem(
      id: it.id,
      title: it.title.isEmpty ? it.id : it.title,
      cover: it.cover,
      src: rawSrc,
      type: it.kind.isEmpty ? 'video' : it.kind,
    );
    await Navigator.of(context).push(CupertinoPageRoute(
      builder: (_) => DetailPage(source: src, item: item),
    ));
    if (mounted) _load();
  }

  String _srcName(String src) {
    final key = src == 't98' ? '98t' : src;
    return findSource(key)?.name ?? src;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: const Text('观看记录', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          TextButton(
            onPressed: (_items.isEmpty || _clearing) ? null : _confirmClear,
            child: const Text('清空', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CupertinoActivityIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: _items.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: 380,
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.history_rounded, size: 40, color: AppColors.text3),
                                const SizedBox(height: 10),
                                Text(
                                  _error ? '加载失败，下拉重试' : '还没有观看记录，去逛逛',
                                  style: const TextStyle(color: AppColors.text3, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 28),
                      itemCount: _items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _card(_items[i]),
                    ),
            ),
    );
  }

  Widget _card(HistoryItem it) {
    final cover = MediaHubApi.coverUrl(it.src, {'cover': it.cover, 'id': it.id});
    final epLabel = it.epProgressLabel;
    final sub = [_srcName(it.src), if (epLabel.isNotEmpty) epLabel].join(' · ');
    final timeText = formatHistoryTime(it.ts, now: widget.clock?.call());
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _open(it),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 108,
                  height: 64,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(color: const Color(0xFFE3EBE8)),
                      if (cover.isNotEmpty)
                        RouteImage(
                          src: it.src,
                          url: cover,
                          fit: BoxFit.cover,
                          cacheWidth: 320,
                          errorWidget: const SizedBox.shrink(),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      it.title.isEmpty ? it.id : it.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.3),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: AppColors.text2),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      timeText,
                      style: const TextStyle(fontSize: 10, color: AppColors.text3),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
