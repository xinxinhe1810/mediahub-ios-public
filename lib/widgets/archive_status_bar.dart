import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api/mediahub_api.dart';
import '../theme/tokens.dart';

/// v4.2 归档状态条：仅在“保存中 / 部分保存”时显示轻提示；
/// 部分保存时可只重试缺项（POST /v4/archives/{id}/retry，带 Idempotency-Key）。
class ArchiveStatusBar extends StatefulWidget {
  final Map<String, dynamic> archive;
  final ValueChanged<Map<String, dynamic>>? onRetried;
  const ArchiveStatusBar({super.key, required this.archive, this.onRetried});

  @override
  State<ArchiveStatusBar> createState() => _ArchiveStatusBarState();
}

class _ArchiveStatusBarState extends State<ArchiveStatusBar> {
  bool _busy = false;
  String _msg = '';

  String get _archiveId {
    final a = widget.archive;
    return '${a['archiveId'] ?? a['archive_id'] ?? ''}';
  }

  String get _state => '${widget.archive['state'] ?? ''}';

  List<String> get _missing {
    final m = widget.archive['missing'];
    if (m is List) return m.map((e) => '$e').where((e) => e.isNotEmpty).toList();
    return const [];
  }

  Future<void> _retryMissing() async {
    if (_archiveId.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
      final resp = await http
          .post(
            Uri.parse('$base/v4/archives/${Uri.encodeComponent(_archiveId)}/retry'),
            headers: {
              ...MediaHubApi.extraHeaders,
              'Content-Type': 'application/json',
              'Idempotency-Key': 'retry_${_archiveId}_${DateTime.now().millisecondsSinceEpoch}',
            },
            body: jsonEncode({'parts': _missing}),
          )
          .timeout(const Duration(seconds: 15));
      final data = resp.body.isEmpty ? <String, dynamic>{} : jsonDecode(resp.body);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final map = data is Map ? data : const {};
        throw Exception('${map['message'] ?? map['error'] ?? 'HTTP ${resp.statusCode}'}');
      }
      final map = data is Map ? data : const {};
      final accepted = map['acceptedParts'] ?? map['accepted_parts'];
      final n = accepted is List ? accepted.length : 0;
      if (mounted) setState(() => _msg = '已提交补齐 $n 个缺项');
      if (map is Map<String, dynamic>) widget.onRetried?.call(map);
    } catch (e) {
      if (mounted) setState(() => _msg = '重试失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.archive;
    if (a.isEmpty || _state == 'verified') return const SizedBox.shrink();
    final partial = _state == 'partial';
    final verified = a['verified'] ?? 0;
    final required = a['required'] ?? 0;
    final missing = _missing;
    final text = partial
        ? '部分保存 · 已校验 $verified/$required${missing.isNotEmpty ? '（缺 ${missing.length} 项）' : ''}'
        : '正在保存到 NAS…';
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(11, 9, 10, 9),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: partial ? AppColors.danger : AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (partial)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: Icon(Icons.error_outline_rounded, size: 15, color: AppColors.danger),
                ),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    color: partial ? AppColors.text : AppColors.text2,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (partial)
                InkWell(
                  borderRadius: BorderRadius.circular(9),
                  onTap: _busy ? null : _retryMissing,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 32, minWidth: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.brand50,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: AppColors.brand),
                    ),
                    child: Text(
                      _busy ? '重试中…' : '只重试缺项 ›',
                      style: const TextStyle(color: AppColors.accent, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
            ],
          ),
          if (_msg.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(_msg, style: const TextStyle(color: AppColors.text2, fontSize: 10)),
            ),
        ],
      ),
    );
  }
}
