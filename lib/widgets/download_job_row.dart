import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../theme/tokens.dart';

/// 下载任务行（v4.4）：点击整行展开/收起分集详情，展开后显示每集状态与失败重试。
/// JobsPage（更多 → 下载记录）与「我的 → 下载」tab 共用，避免两条入口行为不一致。
class DownloadJobRow extends StatefulWidget {
  final Map<String, dynamic> job;
  final VoidCallback? onDetail;
  final VoidCallback? onChanged;
  const DownloadJobRow({super.key, required this.job, this.onDetail, this.onChanged});

  @override
  State<DownloadJobRow> createState() => _DownloadJobRowState();
}

class _DownloadJobRowState extends State<DownloadJobRow> {
  bool _open = false;

  String _statusLabel(String s) {
    switch (s) {
      case 'done':
        return '已完成';
      case 'failed':
        return '失败';
      case 'running':
        return '下载中';
      case 'queued':
      case 'pending':
        return '排队中';
      case 'aborted':
        return '已中止';
      default:
        return s.isEmpty ? '未知' : s;
    }
  }

  Future<void> _retryOne(int id) async {
    try {
      await MediaHubApi.instance.jobsRetry(ids: [id], force: true);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已重新排队该集')));
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('重试失败：$e')));
    }
  }

  Future<void> _retryFailed(Map<String, dynamic> g) async {
    try {
      await MediaHubApi.instance.jobsRetry(src: '${g['src']}', vid: '${g['vid']}');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已重新排队失败集')));
      widget.onChanged?.call();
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
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.job;
    final key = '${r['src'] ?? ''}/${r['vid'] ?? ''}';
    final done = int.tryParse('${r['done'] ?? 0}') ?? 0;
    final total = '${r['total'] ?? '?'}';
    final failed = int.tryParse('${r['failed'] ?? 0}') ?? 0;
    final eps = r['eps'] is List ? (r['eps'] as List).whereType<Map>().toList() : const <Map>[];
    final srcKey = '${r['src'] ?? ''}';
    final srcName = findSource(srcKey)?.name ?? (srcKey.isEmpty ? '未知来源' : srcKey);
    return Container(
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
      child: Column(
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('job-toggle-$key'),
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${r['title'] ?? r['vid'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.35)),
                          const SizedBox(height: 5),
                          Text('$srcName · 完成 $done/$total 集${failed != 0 ? ' · 失败 $failed' : ''}', style: const TextStyle(fontSize: 11, color: AppColors.text2)),
                        ],
                      ),
                    ),
                    if (widget.onDetail != null)
                      TextButton(
                        onPressed: widget.onDetail,
                        child: const Text('详情', style: TextStyle(fontSize: 11)),
                      ),
                    Icon(_open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: AppColors.text3),
                  ],
                ),
              ),
            ),
          ),
          if (_open) ...[
            const Divider(height: 1, color: Color(0xFFF0F4F2)),
            Container(
              key: ValueKey('job-eps-$key'),
              child: Column(
                children: [
                  if (eps.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('暂无分集记录', style: TextStyle(fontSize: 11, color: AppColors.text3)),
                    ),
                  for (final e in eps)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                      child: Row(
                        children: [
                          Expanded(child: Text('第 ${e['ep'] ?? '?'} 集', style: const TextStyle(fontSize: 11))),
                          Text(
                            _statusLabel('${e['status'] ?? ''}'),
                            style: TextStyle(fontSize: 10, color: e['status'] == 'failed' ? AppColors.danger : AppColors.text3),
                          ),
                          if (e['status'] == 'failed' && e['id'] is num)
                            TextButton(
                              onPressed: () => _retryOne((e['id'] as num).toInt()),
                              child: const Text('重试', style: TextStyle(fontSize: 10)),
                            ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                    child: Row(
                      children: [
                        if (failed > 0) TextButton(onPressed: () => _retryFailed(r), child: const Text('重试失败集', style: TextStyle(fontSize: 11))),
                        if (done > 0)
                          TextButton(
                            onPressed: () => _del(r),
                            child: const Text('删除本地文件', style: TextStyle(fontSize: 11, color: AppColors.danger)),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
