/// 观看记录条目（GET /api/history 返回的 items 元素）。
class HistoryItem {
  final String src;
  final String id;
  final String title;
  final String cover;
  final int ep;
  final double progress;
  final double duration;
  final String kind;
  final int ts; // unix 秒
  final int imgs;
  final int videos;

  const HistoryItem({
    required this.src,
    required this.id,
    required this.title,
    this.cover = '',
    this.ep = 0,
    this.progress = 0,
    this.duration = 0,
    this.kind = '',
    this.ts = 0,
    this.imgs = 0,
    this.videos = 0,
  });

  factory HistoryItem.fromJson(Map<String, dynamic> j) => HistoryItem(
        src: '${j['src'] ?? ''}',
        id: '${j['id'] ?? ''}',
        title: '${j['title'] ?? ''}',
        cover: '${j['cover'] ?? ''}',
        ep: _toInt(j['ep']),
        progress: _toDouble(j['progress']),
        duration: _toDouble(j['duration']),
        kind: '${j['kind'] ?? ''}',
        ts: _toInt(j['ts']),
        imgs: _toInt(j['imgs']),
        videos: _toInt(j['videos']),
      );

  static int _toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.round();
    return int.tryParse('${v ?? ''}') ?? 0;
  }

  static double _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}') ?? 0;
  }

  /// 集数 / 进度百分比文案，例如「第 3 集 · 42%」。没有可展示字段时返回空串。
  String get epProgressLabel {
    final parts = <String>[];
    if (ep > 0) parts.add('第 $ep 集');
    int? pct;
    if (duration > 0 && progress > 0) {
      pct = (progress / duration * 100).clamp(0, 100).round();
    } else if (duration <= 0 && progress > 0 && progress <= 1) {
      pct = (progress * 100).clamp(0, 100).round();
    }
    if (pct != null && pct > 0) parts.add('$pct%');
    return parts.join(' · ');
  }
}

/// 相对时间：今天 14:02 / 昨天 14:02 / 3 天前 / 2026-01-01。
String formatHistoryTime(int ts, {DateTime? now}) {
  if (ts <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = today.difference(day).inDays;
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  if (diff <= 0) return '今天 $hm';
  if (diff == 1) return '昨天 $hm';
  if (diff < 7) return '$diff 天前';
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}
