import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// 安全声明式客户端直连解析规则（禁止任意脚本执行，仅允许白名单 HTTPS + json_path/regex 提取）。
class DeclarativePlayRule {
  final String source;
  final bool enabled;
  final int timeoutMs;
  final int ttlSec;
  final Set<String> allowedHosts;
  final Map<String, String> headers;
  final String urlTemplate;
  final String extractType; // json_path | regex | url
  final String extractExpr;
  final String stripPrefix;

  const DeclarativePlayRule({
    required this.source,
    required this.enabled,
    required this.timeoutMs,
    required this.ttlSec,
    required this.allowedHosts,
    required this.headers,
    required this.urlTemplate,
    required this.extractType,
    required this.extractExpr,
    this.stripPrefix = '',
  });

  static DeclarativePlayRule? fromJson(Map<String, dynamic> j) {
    final src = '${j['source'] ?? ''}'.trim();
    final play = j['play'];
    if (src.isEmpty || play is! Map) return null;
    final ext = play['extract'];
    if (ext is! Map) return null;
    final etype = '${ext['type'] ?? ''}'.trim();
    final expr = '${ext['expr'] ?? ''}'.trim();
    if (etype != 'json_path' && etype != 'regex' && etype != 'url') return null;
    if (etype != 'url' && expr.isEmpty) return null;
    final stripPrefix = '${play['stripPrefix'] ?? ''}'.trim();
    final hosts = <String>{};
    if (j['allowedHosts'] is List) {
      for (final h in (j['allowedHosts'] as List)) {
        final s = '$h'.trim().toLowerCase();
        if (s.isNotEmpty) hosts.add(s);
      }
    }
    if (hosts.isEmpty) return null;
    final tpl = '${play['urlTemplate'] ?? ''}'.trim();
    final probe = Uri.tryParse(tpl.replaceAll('{id}', '1').replaceAll('{ep}', '1'));
    if (probe == null || probe.scheme != 'https' || !hosts.contains(probe.host.toLowerCase())) {
      return null;
    }
    final hd = <String, String>{};
    if (j['headers'] is Map) {
      (j['headers'] as Map).forEach((k, v) => hd['$k'] = '$v');
    }
    return DeclarativePlayRule(
      source: src,
      enabled: j['enabled'] != false,
      timeoutMs: (int.tryParse('${j['timeoutMs'] ?? 3500}') ?? 3500).clamp(1000, 8000),
      ttlSec: (int.tryParse('${j['ttlSec'] ?? 480}') ?? 480).clamp(30, 3600),
      allowedHosts: hosts,
      headers: hd,
      urlTemplate: tpl,
      extractType: etype,
      extractExpr: expr,
      stripPrefix: stripPrefix,
    );
  }
}

class ClientResolvedPlay {
  final String url;
  final Map<String, String> headers;
  final int ttlMs;
  const ClientResolvedPlay({required this.url, required this.headers, required this.ttlMs});
}

/// 客户端声明式直连解析引擎：
/// 1. 在客户端用手机网络和 CPU 直接解析白名单源，减轻 NAS 并发压力；
/// 2. 严格校验 HTTPS 与 host 白名单，拒绝任何远程可执行脚本；
/// 3. 连续失败自动熔断冷却，超时或失败无感回退 NAS 后端解析。
class ClientResolver {
  ClientResolver._();
  static final ClientResolver instance = ClientResolver._();

  final Map<String, DeclarativePlayRule> _rules = {};
  final Map<String, int> _failCount = {};
  final Map<String, int> _cooldownUntil = {};
  bool _loaded = false;
  Future<void>? _loading;

  static const int _maxFailsBeforeCooldown = 2;
  static const int _cooldownMs = 5 * 60 * 1000;

  void loadRulesFromJson(Map<String, dynamic> doc) {
    _rules.clear();
    final list = doc['rules'];
    if (list is List) {
      for (final raw in list) {
        if (raw is Map) {
          final parsed = DeclarativePlayRule.fromJson(raw.cast<String, dynamic>());
          if (parsed != null && parsed.enabled) {
            _rules[parsed.source] = parsed;
          }
        }
      }
    }
    _loaded = true;
  }

  /// 该源是否有可用的客户端直连规则（没有就不能手选「客户端直连」）。
  bool supports(String src) => _rules.containsKey(src);

  Future<void> ensureLoaded(Future<Map<String, dynamic>?> Function() fetcher) async {
    if (_loaded) return;
    _loading ??= () async {
      try {
        final doc = await fetcher();
        if (doc != null) loadRulesFromJson(doc);
      } catch (_) {
        // 规则获取失败不影响正常走 NAS
      } finally {
        _loaded = true;
        _loading = null;
      }
    }();
    return _loading;
  }

  bool isCoolingDown(String src, {int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return (_cooldownUntil[src] ?? 0) > now;
  }

  void recordFailure(String src, {int? nowMs}) {
    final n = (_failCount[src] ?? 0) + 1;
    _failCount[src] = n;
    if (n >= _maxFailsBeforeCooldown) {
      final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      _cooldownUntil[src] = now + _cooldownMs;
    }
  }

  void recordSuccess(String src) {
    _failCount.remove(src);
    _cooldownUntil.remove(src);
  }

  static String? extractFromBody(String body, String extractType, String extractExpr) {
    if (extractType == 'json_path') {
      try {
        dynamic cur = jsonDecode(body);
        for (final part in extractExpr.split('.')) {
          if (part.isEmpty) continue;
          if (cur is Map) {
            cur = cur[part];
          } else if (cur is List) {
            final idx = int.tryParse(part);
            cur = (idx != null && idx >= 0 && idx < cur.length) ? cur[idx] : null;
          } else {
            return null;
          }
        }
        final out = cur == null ? '' : '$cur'.trim();
        return out.isNotEmpty ? out : null;
      } catch (_) {
        return null;
      }
    }
    if (extractType == 'regex') {
      try {
        final m = RegExp(extractExpr).firstMatch(body);
        if (m == null) return null;
        final val = (m.groupCount >= 1 ? m.group(1) : m.group(0))?.trim() ?? '';
        return val.isNotEmpty ? val : null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<ClientResolvedPlay?> tryResolvePlay(
    String src,
    String id, {
    int ep = 1,
    Future<String> Function(Uri uri, Map<String, String> headers, Duration timeout)? httpGet,
  }) async {
    final rule = _rules[src];
    if (rule == null || !rule.enabled || isCoolingDown(src)) return null;
    var _id = id;
    if (rule.stripPrefix.isNotEmpty && _id.startsWith(rule.stripPrefix)) {
      _id = _id.substring(rule.stripPrefix.length);
    }
    if (_id.isEmpty) return null;
    final rawUrl = rule.urlTemplate
        .replaceAll('{id}', Uri.encodeQueryComponent(_id))
        .replaceAll('{ep}', '$ep');
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.scheme != 'https' || !rule.allowedHosts.contains(uri.host.toLowerCase())) {
      return null;
    }
    try {
      final timeout = Duration(milliseconds: rule.timeoutMs);
      final body = httpGet != null
          ? await httpGet(uri, rule.headers, timeout)
          : await _defaultGet(uri, rule.headers, timeout);
      final mediaUrl = rule.extractType == 'url'
          ? rawUrl
          : extractFromBody(body, rule.extractType, rule.extractExpr);
      if (mediaUrl == null || mediaUrl.isEmpty) {
        recordFailure(src);
        return null;
      }
      final mediaUri = Uri.tryParse(mediaUrl);
      if (mediaUri == null || (mediaUri.scheme != 'https' && mediaUri.scheme != 'http')) {
        recordFailure(src);
        return null;
      }
      recordSuccess(src);
      return ClientResolvedPlay(
        url: mediaUrl,
        headers: rule.headers,
        ttlMs: rule.ttlSec * 1000,
      );
    } catch (_) {
      recordFailure(src);
      return null;
    }
  }

  Future<String> _defaultGet(Uri uri, Map<String, String> headers, Duration timeout) async {
    final resp = await http.get(uri, headers: headers).timeout(timeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    return utf8.decode(resp.bodyBytes);
  }
}
