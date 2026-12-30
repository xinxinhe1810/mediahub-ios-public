import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mediahub_api.dart';

/// 服务端配置。支持两种方式：
/// 1. 手动填写 MediaHub 服务端地址；
/// 2. 导入配置文本 / 配置链接（HGhub 风格 JSON，字段名做了常见别名兼容）。
class ServerProfile {
  final String name;
  final String baseUrl;
  final Map<String, String> headers;

  const ServerProfile({
    required this.name,
    required this.baseUrl,
    this.headers = const {},
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'baseUrl': baseUrl,
        'headers': headers,
      };

  factory ServerProfile.fromJson(Map<String, dynamic> j) {
    final h = <String, String>{};
    final rawH = j['headers'];
    if (rawH is Map) {
      rawH.forEach((k, v) {
        if ('$k'.trim().isNotEmpty && '$v'.trim().isNotEmpty) h['$k'] = '$v';
      });
    }
    return ServerProfile(
      name: '${j['name'] ?? 'MediaHub'}',
      baseUrl: ServerConfig.normalizeBase('${j['baseUrl'] ?? ''}'),
      headers: h,
    );
  }
}

class ServerConfig {
  ServerConfig._();

  static const String defaultBaseUrl = String.fromEnvironment(
    'MH_API',
    defaultValue: 'http://127.0.0.1:8890',
  );
  static const String _keyBase = 'mh_server_base_url';
  static const String _keyName = 'mh_server_name';
  static const String _keyHeaders = 'mh_server_headers';

  static String name = 'MediaHub';
  static Map<String, String> headers = {};

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final saved = (p.getString(_keyBase) ?? '').trim();
      final base = normalizeBase(saved.isEmpty ? defaultBaseUrl : saved);
      final n = (p.getString(_keyName) ?? '').trim();
      final hj = p.getString(_keyHeaders);
      var hd = <String, String>{};
      if (hj != null && hj.isNotEmpty) {
        final d = jsonDecode(hj);
        if (d is Map) {
          d.forEach((k, v) => hd['$k'] = '$v');
        }
      }
      name = n.isEmpty ? 'MediaHub' : n;
      headers = hd;
      MediaHubApi.baseUrl = base;
      MediaHubApi.extraHeaders = hd;
    } catch (_) {
      MediaHubApi.baseUrl = normalizeBase(defaultBaseUrl);
    }
  }

  /// 规范化地址：去首尾空白/尾斜杠；用户漏写 http:// 时补 http://。
  static String normalizeBase(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return defaultBaseUrl;
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static Future<void> save(ServerProfile profile) async {
    final base = normalizeBase(profile.baseUrl);
    final n = profile.name.trim().isEmpty ? 'MediaHub' : profile.name.trim();
    final p = await SharedPreferences.getInstance();
    await p.setString(_keyBase, base);
    await p.setString(_keyName, n);
    await p.setString(_keyHeaders, jsonEncode(profile.headers));
    name = n;
    headers = Map<String, String>.from(profile.headers);
    MediaHubApi.baseUrl = base;
    MediaHubApi.extraHeaders = headers;
  }

  /// 从任意配置文本或配置链接解析出服务端配置。
  /// 支持的 JSON 字段别名：baseUrl/base_url/server/api/url/host；
  /// token/apiKey/api_key/key → Authorization Bearer（若没有 headers.authorization）。
  static Future<ServerProfile> importFrom(String rawInput) async {
    var text = rawInput.trim();
    if (text.isEmpty) throw const FormatException('配置内容为空');
    if (text.startsWith('mediahub://')) {
      final u = Uri.tryParse(text);
      final q = u?.queryParameters ?? const <String, String>{};
      text = (q['url'] ?? q['config'] ?? q['baseUrl'] ?? q['base'] ?? '').trim();
      if (text.isEmpty) throw const FormatException('mediahub:// 链接里没有配置地址');
    }
    if (text.startsWith('http://') || text.startsWith('https://')) {
      final r = await http.get(Uri.parse(text), headers: const {'Accept': 'application/json, text/plain, */*'})
          .timeout(const Duration(seconds: 12));
      if (r.statusCode < 200 || r.statusCode >= 300) {
        throw Exception('拉取配置失败：HTTP ${r.statusCode}');
      }
      text = utf8.decode(r.bodyBytes).trim();
    }
    // 也接受 base64 包装的配置
    if (text.isNotEmpty && !text.startsWith('{') && !text.startsWith('[')) {
      try {
        final decoded = utf8.decode(base64Decode(text));
        if (decoded.trim().startsWith('{')) text = decoded.trim();
      } catch (_) {}
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map) throw const FormatException('配置不是 JSON 对象');
    final j = decoded.cast<String, dynamic>();
    final base = '${j['baseUrl'] ?? j['base_url'] ?? j['server'] ?? j['api'] ?? j['url'] ?? j['host'] ?? ''}';
    if (base.trim().isEmpty) throw const FormatException('配置里缺少 baseUrl/server/url');
    final hd = <String, String>{};
    final rh = j['headers'];
    if (rh is Map) {
      rh.forEach((k, v) {
        if ('$k'.trim().isNotEmpty && '$v'.trim().isNotEmpty) hd['$k'] = '$v';
      });
    }
    final tok = '${j['token'] ?? j['apiKey'] ?? j['api_key'] ?? j['key'] ?? ''}'.trim();
    if (tok.isNotEmpty) {
      final hasAuth = hd.keys.any((k) => k.toLowerCase() == 'authorization');
      if (!hasAuth) hd['Authorization'] = tok.toLowerCase().startsWith('bearer ') ? tok : 'Bearer $tok';
    }
    return ServerProfile(
      name: '${j['name'] ?? j['title'] ?? j['serverName'] ?? 'MediaHub'}',
      baseUrl: normalizeBase(base),
      headers: hd,
    );
  }
}
