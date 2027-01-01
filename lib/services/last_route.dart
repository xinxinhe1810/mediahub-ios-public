import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 某源上次成功播放的线路 + 路径记录。
class LastRoute {
  final String route; // client | direct | proxy
  final String line; // 线路标识（code/name/id 任一）
  final int ts; // 写入时间戳（毫秒）

  const LastRoute({required this.route, required this.line, required this.ts});

  static const int ttlMs = 7 * 24 * 60 * 60 * 1000;

  bool isFresh([int? now]) {
    final t = now ?? DateTime.now().millisecondsSinceEpoch;
    if (ts <= 0) return false;
    if (ts > t + 60 * 1000) return false; // 未来时间（时钟回拨）不信任
    return t - ts < ttlMs;
  }

  Map<String, dynamic> toJson() => {'route': route, 'line': line, 'ts': ts};

  static LastRoute? fromJson(Object? raw) {
    try {
      final m = raw is Map ? raw : (raw is String ? jsonDecode(raw) : null);
      if (m is! Map) return null;
      final route = '${m['route'] ?? ''}'.trim();
      if (route.isEmpty) return null;
      return LastRoute(
        route: route,
        line: '${m['line'] ?? ''}'.trim(),
        ts: int.tryParse('${m['ts'] ?? ''}') ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 同源记住上次成功线路（per-source，SharedPreferences key: last_route_<src>，7 天有效）。
class LastRouteStore {
  LastRouteStore._();

  static const String keyPrefix = 'last_route_';

  /// 进程内缓存：播放路径可同步读取。
  static final Map<String, LastRoute?> _mem = {};

  static String keyFor(String src) => '$keyPrefix$src';

  /// 同步读取（仅内存缓存，未加载过返回 null）。
  static LastRoute? sync(String src) {
    if (src.isEmpty) return null;
    final r = _mem[src];
    if (r == null) return null;
    if (!r.isFresh()) {
      _mem[src] = null;
      return null;
    }
    return r;
  }

  static Future<LastRoute?> get(String src) async {
    if (src.isEmpty) return null;
    if (_mem.containsKey(src)) {
      final cached = _mem[src];
      if (cached != null && cached.isFresh()) return cached;
      if (cached == null) return null;
    }
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(keyFor(src));
      final r = LastRoute.fromJson(raw);
      if (r == null || !r.isFresh()) {
        _mem[src] = null;
        if (raw != null) {
          try { await sp.remove(keyFor(src)); } catch (_) {}
        }
        return null;
      }
      _mem[src] = r;
      return r;
    } catch (_) {
      return null;
    }
  }

  /// 播放成功后写入（换线路成功也调用）。route=local 不记录：本地命中不应影响在线线路选择。
  static Future<void> save(String src, {required String route, String line = ''}) async {
    if (src.isEmpty || route.isEmpty || route == 'local') return;
    final r = LastRoute(
      route: route,
      line: line.trim(),
      ts: DateTime.now().millisecondsSinceEpoch,
    );
    _mem[src] = r;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(keyFor(src), jsonEncode(r.toJson()));
    } catch (_) {}
  }

  static Future<void> clear(String src) async {
    if (src.isEmpty) return;
    _mem[src] = null;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(keyFor(src));
    } catch (_) {}
  }

  static void clearMemoryCache() => _mem.clear();

  /// 线路条目的稳定标识：name 优先（跨条目同名），其次 code / id。
  static String lineKey(Map<String, String> line) {
    for (final k in const ['name', 'code', 'id']) {
      final v = (line[k] ?? '').trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  /// 按 code / name / id 匹配线路。
  static bool lineMatches(Map<String, String> line, String want) {
    final w = want.trim().toLowerCase();
    if (w.isEmpty) return false;
    for (final k in const ['code', 'name', 'id']) {
      if ((line[k] ?? '').trim().toLowerCase() == w) return true;
    }
    return false;
  }

  /// 在 b 的线路列表里找同名 line，返回下标；没有返回 null。
  static int? matchLineIndex(List<Map<String, String>> lines, String want) {
    if (want.trim().isEmpty) return null;
    for (var i = 0; i < lines.length; i++) {
      if (lineMatches(lines[i], want)) return i;
    }
    return null;
  }
}
