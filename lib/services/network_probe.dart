import 'dart:io';

import 'package:http/http.dart' as http;

import '../api/mediahub_api.dart';
import 'route_ranker.dart';

/// 启动网络探测（v4.3）：探测当前到 NAS 属于 LAN / Tailscale / IPv6 公网 / 普通公网，
/// 并把探测结果与时间戳写入 RouteRanker，避免沿用旧的四档路径排序缓存。
class NetworkProbe {
  static NetworkScope? scope;
  static int rttMs = 0;
  static DateTime? probedAt;

  static const Duration freshTtl = Duration(minutes: 10);

  static bool get hasFresh => probedAt != null && DateTime.now().difference(probedAt!) < freshTtl;

  /// 探测 baseUrl（默认当前 MediaHubApi.baseUrl）：HEAD /api/s/ui 计 RTT。
  /// 失败时不覆盖已有探测结果，仅返回 null（不阻塞启动）。
  static Future<NetworkScope?> run({
    String? baseUrl,
    http.Client? client,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final base = (baseUrl ?? MediaHubApi.baseUrl).replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return null;
    final c = client ?? http.Client();
    final t0 = DateTime.now();
    int? ms;
    try {
      final r = await c.head(Uri.parse('$base/api/s/ui')).timeout(timeout);
      if (r.statusCode >= 200 && r.statusCode < 500) {
        ms = DateTime.now().difference(t0).inMilliseconds;
      }
    } catch (_) {
      ms = null;
    } finally {
      if (client == null) {
        try { c.close(); } catch (_) {}
      }
    }
    if (ms == null) {
      // 探测失败：仍标记一次探测时间，但保持原有 scope 推断（不写入错误新鲜度）
      return null;
    }
    final s = RouteRanker.detectScope(base, nasRttMs: ms);
    scope = s;
    rttMs = ms;
    probedAt = DateTime.now();
    RouteRanker.instance.applyProbe(scope: s, rttMs: ms);
    return s;
  }

  /// 纯 TCP 连接探测（不依赖 HTTP 服务可用性，适用于只开端口的情况）。
  static Future<int?> tcpPing(String host, int port, {Duration timeout = const Duration(seconds: 2)}) async {
    final t0 = DateTime.now();
    try {
      final socket = await Socket.connect(host, port, timeout: timeout);
      socket.destroy();
      return DateTime.now().difference(t0).inMilliseconds;
    } catch (_) {
      return null;
    }
  }

  static void resetForTest() {
    scope = null;
    rttMs = 0;
    probedAt = null;
  }
}
