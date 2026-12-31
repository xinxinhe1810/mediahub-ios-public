/// MediaHub v4.2 网络感知 4 档路径动态排序器：
/// - 4 档路径：local（NAS 本地）、client（端侧解析）、direct（直连 CDN）、proxy（NAS 代理）
/// - 在家里局域网（LAN，低延迟千兆内网）：本地 > 端侧 > 直连 > 代理
/// - 在外网（IPv6 / Tailscale 100.64.0.0/10 / 公网域名 / 高 RTT）：
///   在线源优先 端侧 > 直连 > 本地 > 代理，避免抢占家用宽带稀缺上行带宽！
/// - 实时记录各源每条路径的成功/失败与耗时，自动把反复慢或失败的路径降权，也支持手动置顶。
enum MediaLoadPath { local, client, direct, proxy }

enum NetworkScope { lan, tailscale, ipv6Wan, publicWan }

class RouteRanker {
  RouteRanker._();
  static final RouteRanker instance = RouteRanker._();

  final Map<String, int> _penalties = {}; // "src|path" -> penalty score
  int _lastNasRttMs = 15;

  // 启动网络探测提供的新鲜度（v4.3）：TTL 内优先用探测到的 scope，避免沿用旧排序结论。
  NetworkScope? _probedScope;
  int _probeRttMs = 0;
  DateTime? _probedAt;
  static const Duration probeTtl = Duration(minutes: 10);

  void recordNasRtt(int ms) {
    if (ms > 0) _lastNasRttMs = ms;
  }

  int get lastNasRttMs => _lastNasRttMs;

  void applyProbe({required NetworkScope scope, required int rttMs}) {
    _probedScope = scope;
    _probeRttMs = rttMs > 0 ? rttMs : 0;
    _probedAt = DateTime.now();
    if (rttMs > 0) _lastNasRttMs = rttMs;
  }

  bool get hasFreshProbe =>
      _probedScope != null &&
      _probedAt != null &&
      DateTime.now().difference(_probedAt!) < probeTtl;

  DateTime? get probedAt => _probedAt;
  NetworkScope? get probedScope => _probedScope;

  void clearProbe() {
    _probedScope = null;
    _probeRttMs = 0;
    _probedAt = null;
  }

  /// 自动识别当前连接的 NAS 属于局域网、Tailscale、IPv6 公网还是普通公网。
  static NetworkScope detectScope(String baseUrl, {int? nasRttMs}) {
    final uri = Uri.tryParse(baseUrl);
    final host = (uri?.host ?? '').toLowerCase().replaceAll('[', '').replaceAll(']', '');
    if (host.isEmpty || host == 'localhost' || host == '127.0.0.1' || host.endsWith('.local')) {
      return NetworkScope.lan;
    }
    // Tailscale CGNAT 100.64.0.0/10 (100.64.x.x ~ 100.127.x.x) 或 *.ts.net
    if (host.endsWith('.ts.net') || _isTailscaleIpv4(host)) {
      return NetworkScope.tailscale;
    }
    if (host.contains(':')) {
      // IPv6 链路本地/私有 ULA (fe80:: / fc00:: / fd00::) 算局域网，其余公网 IPv6 算外网
      if (host.startsWith('fe80:') || host.startsWith('fc') || host.startsWith('fd') || host == '::1') {
        return NetworkScope.lan;
      }
      return NetworkScope.ipv6Wan;
    }
    if (_isPrivateIpv4(host)) {
      // 即便是内网 IP，如果实测 RTT 很高（>80ms，例如 VPN 路由转发），按外网保守策略处理
      if (nasRttMs != null && nasRttMs > 80) return NetworkScope.publicWan;
      return NetworkScope.lan;
    }
    return NetworkScope.publicWan;
  }

  static bool isWanScope(NetworkScope s) => s != NetworkScope.lan;

  static bool _isPrivateIpv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == null || b == null) return false;
    return a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31);
  }

  static bool _isTailscaleIpv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    return a == 100 && b != null && b >= 64 && b <= 127;
  }

  void noteOutcome(String src, MediaLoadPath path, {required bool ok, int? ms}) {
    final k = '$src|${path.name}';
    final cur = _penalties[k] ?? 0;
    if (ok) {
      final slowPenalty = (ms != null && ms > 4500) ? 1 : 0;
      _penalties[k] = (cur - 2 + slowPenalty).clamp(0, 10);
    } else {
      _penalties[k] = (cur + 3).clamp(0, 10);
    }
  }

  void reset() => _penalties.clear();

  /// 返回按当前网络环境与历史健康度动态排好序的 4 档路径列表。
  List<MediaLoadPath> rank({
    required String src,
    required String baseUrl,
    bool isLocalOnlySource = false,
    bool hasNasCache = false,
    MediaLoadPath? manualPreferred,
    int? nasRttMs,
  }) {
    if (isLocalOnlySource || src == 'local' || src == 'av' || src == 'gal') {
      return const [MediaLoadPath.local];
    }
    final scope = hasFreshProbe
        ? _probedScope!
        : detectScope(baseUrl, nasRttMs: nasRttMs ?? (_probeRttMs > 0 ? _probeRttMs : _lastNasRttMs));
    final wan = isWanScope(scope);

    // 基础顺序：
    // - 局域网（LAN）：已有 NAS 本地缓存最快 -> 端侧 -> 直连 -> 代理
    // - 外网（IPv6 / Tailscale / 公网）：在线内容优先 端侧 -> 直连，不挤占家用宽带上行；本地副本放第 3 位兜底
    final base = wan
        ? <MediaLoadPath>[
            MediaLoadPath.client,
            MediaLoadPath.direct,
            if (hasNasCache) MediaLoadPath.local,
            MediaLoadPath.proxy,
          ]
        : <MediaLoadPath>[
            if (hasNasCache) MediaLoadPath.local,
            MediaLoadPath.client,
            MediaLoadPath.direct,
            MediaLoadPath.proxy,
          ];

    // 按实时失败罚分做稳定重排
    final scored = <(MediaLoadPath, int, int)>[];
    for (var i = 0; i < base.length; i++) {
      final p = base[i];
      final pen = _penalties['$src|${p.name}'] ?? 0;
      scored.add((p, pen, i));
    }
    scored.sort((a, b) {
      final cmp = a.$2.compareTo(b.$2);
      return cmp != 0 ? cmp : a.$3.compareTo(b.$3);
    });
    final ordered = scored.map((e) => e.$1).toList();

    // 若用户手动指定路径，放到最前面
    if (manualPreferred != null) {
      ordered.remove(manualPreferred);
      ordered.insert(0, manualPreferred);
    }
    return ordered;
  }

  /// 外网模式下建议的封面预加载并发上限（防止几十张图把家用宽带 30M 上行挤爆）。
  static int recommendedImageConcurrency(String baseUrl, {int? nasRttMs}) {
    return isWanScope(detectScope(baseUrl, nasRttMs: nasRttMs)) ? 2 : 6;
  }

  static String labelOf(MediaLoadPath p) {
    switch (p) {
      case MediaLoadPath.local:
        return '本地';
      case MediaLoadPath.client:
        return '端侧';
      case MediaLoadPath.direct:
        return '直连';
      case MediaLoadPath.proxy:
        return '代理';
    }
  }
}
