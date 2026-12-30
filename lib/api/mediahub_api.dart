import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/local_dir.dart';
import '../models/models.dart';

class MediaHubApi {
  MediaHubApi._();
  static final MediaHubApi instance = MediaHubApi._();

  /// 可在设置里覆盖；默认走家里局域网 MediaHub API。
  static String baseUrl =
      const String.fromEnvironment('MH_API', defaultValue: 'http://127.0.0.1:8890');
  static Map<String, String> extraHeaders = const {};

  static String get _base => baseUrl.replaceAll(RegExp(r'/+$'), '');

  static String imageUrl(String u) {
    final s = u.trim();
    if (s.isEmpty) return '';
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    if (s.startsWith('/')) return '$_base$s';
    return '$_base/$s';
  }

  /// 缩略图/预览图地址：尽量让服务端/客户端少拉原图。
  static String thumbUrl(String u, {int w = 400}) {
    final full = imageUrl(u);
    if (full.isEmpty) return '';
    if (full.contains('w=')) return full;
    if (full.contains('/api/s/img?') || full.contains('/api/plugins/img?') || full.contains('/api/av/img?') || full.contains('/api/tx/cover?')) {
      return '$full${full.contains('?') ? '&' : '?'}w=$w';
    }
    return full;
  }

  static String m3u8Url(String src, String id, {int ep = 1}) {
    return '$_base/api/s/m3u8?src=${Uri.encodeQueryComponent(src)}'
        '&id=${Uri.encodeQueryComponent(id)}&ep=$ep';
  }

  static String playUrl(String src, String id, {int ep = 1}) {
    if (src == 'local') {
      return '$_base/api/ls/play?id=${Uri.encodeQueryComponent(id)}';
    }
    if (src == 'av') {
      return '$_base/api/av/stream?id=${Uri.encodeQueryComponent(id)}';
    }
    return m3u8Url(src, id, ep: ep);
  }

  /// 原站页面地址（不是播放直链），未收录的源返回空。
  static String siteUrl(String src, String id) {
    switch (src) {
      case 'tx':
        return 'https://tangxinvlog.app/v/$id/';
      case 'hg':
        return 'https://huangguoai.com/video/$id/';
      case 'hjw':
        return 'https://haijiaowang.com/archives/$id/';
      case 'yg':
        return 'https://ygdj34.com/video/$id/';
      case 'hv':
        return 'https://huang.video/videos/$id';
      case 'cos':
        return 'https://xxcosplay.com/albums/$id';
      case 'dy':
        return 'https://dyttzy.com';
      default:
        return '';
    }
  }

  static final Map<String, String> _imgRouteCache = {};
  static final Map<String, bool> _imgWebviewCache = {};

  static String localImageRoute(String url) {
    final u = url.trim();
    if (u.isEmpty) return '';
    if (u.contains('/files/') || u.contains('/api/av/') || u.contains('/api/ls/') ||
        u.contains('/api/gal/') || u.contains('/api/98t/') || u.contains('/api/hjw/limg') ||
        u.contains('/api/plugins/media')) {
      return 'local';
    }
    return '';
  }

  static void clearImageRouteCache(String src) { _imgRouteCache.remove(src); _imgWebviewCache.remove(src); }

  static void noteImageFallback(String src) {
    if (src.isNotEmpty) _imgRouteCache[src] = 'proxy';
  }

  /// 上报实际线路耗时，后端据此按源选最快 CDN/代理。
  Future<void> reportRoute(String src, String kind, String route, int ms, bool ok) async {
    if (src.isEmpty || route.isEmpty) return;
    try {
      final uri = Uri.parse('$baseUrl/api/net/report');
      await http.post(uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'src': src, 'kind': kind, 'route': route, 'ms': ms, 'ok': ok}))
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  Future<String> imageRoute(String src, String url) async {
    final local = localImageRoute(url);
    if (local.isNotEmpty) return local;
    if (src.isEmpty) return 'proxy';
    if (_imgRouteCache.containsKey(src)) return _imgRouteCache[src]!;
    try {
      final d = await _getJson('/api/net/route?src=${Uri.encodeQueryComponent(src)}', timeout: const Duration(seconds: 6));
      var r = 'proxy';
      if (d is Map) {
        final v = '${d['img'] ?? 'proxy'}';
        if (v == 'direct' || v == 'local') r = v;
        _imgWebviewCache[src] = d['img_webview'] == true;
      }
      _imgRouteCache[src] = r;
      return r;
    } catch (_) {
      _imgRouteCache[src] = 'proxy';
      return 'proxy';
    }
  }

  /// 只有后端显式配置允许的源才启用 WebView 图片兜底，默认不启用。
  Future<bool> imageWebviewAllowed(String src) async {
    if (src.isEmpty) return false;
    if (_imgWebviewCache.containsKey(src)) return _imgWebviewCache[src]!;
    try {
      final d = await _getJson('/api/net/route?src=${Uri.encodeQueryComponent(src)}', timeout: const Duration(seconds: 6));
      if (d is Map) {
        _imgWebviewCache[src] = d['img_webview'] == true;
        final v = '${d['img'] ?? ''}';
        if (v == 'direct' || v == 'local') _imgRouteCache[src] = v;
      }
    } catch (_) {
      _imgWebviewCache[src] = false;
    }
    return _imgWebviewCache[src] ?? false;
  }

  Future<dynamic> _getJson(String path, {Duration timeout = const Duration(seconds: 30)}) async {
    final r = await http.get(Uri.parse('$_base$path'), headers: extraHeaders).timeout(timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw Exception('HTTP ${r.statusCode}');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<ListResult> list(String src, String kind, {int page = 1}) async {
    final path = '/api/s/list?src=${Uri.encodeQueryComponent(src)}'
        '&kind=${Uri.encodeQueryComponent(kind)}&page=$page&meta=1';
    final data = await _getJson(path);
    List raw;
    if (data is Map && data['items'] is List) {
      raw = data['items'] as List;
    } else if (data is List) {
      raw = data;
    } else {
      raw = const [];
    }
    final items = raw
        .whereType<Map>()
        .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty && e.title.isNotEmpty)
        .toList();
    // 不少源（如海角）每页 16~19 条且接口返回裸数组、没有 has_more；只要本页非空就继续下一页，空页/重复页再停
    final hasMore = data is Map
        ? (data['has_more'] == true || (data['has_more'] == null && items.isNotEmpty))
        : items.isNotEmpty;
    return ListResult(items, hasMore);
  }

  Future<Set<int>> doneEps(String src, String vid, String title) async {
    try {
      final d = await _getJson('/api/s/done_eps?src=${Uri.encodeQueryComponent(src)}&vid=${Uri.encodeQueryComponent(vid)}&title=${Uri.encodeQueryComponent(title)}', timeout: const Duration(seconds: 12));
      if (d is Map && d['eps'] is List) {
        return (d['eps'] as List).map((x) => int.tryParse('$x') ?? 0).where((x) => x > 0).toSet();
      }
    } catch (_) {}
    return <int>{};
  }

  static String epThumbUrl(String src, String vid, int ep, String title) {
    return '$_base/api/s/epthumb?src=${Uri.encodeQueryComponent(src)}&vid=${Uri.encodeQueryComponent(vid)}&ep=$ep&title=${Uri.encodeQueryComponent(title)}';
  }

  Future<MediaDetail> detail(String src, String id) async {
    final data = await _getJson(
      '/api/s/detail?src=${Uri.encodeQueryComponent(src)}&id=${Uri.encodeQueryComponent(id)}',
      timeout: const Duration(seconds: 40),
    );
    if (data is! Map) throw Exception('详情格式异常');
    return MediaDetail.fromJson(data.cast<String, dynamic>());
  }

  Future<List<SourceDef>> fetchUiSources() async {
    final data = await _getJson('/api/s/ui', timeout: const Duration(seconds: 10));
    if (data is! Map || data['sources'] is! List) return const [];
    final out = <SourceDef>[];
    for (final raw in (data['sources'] as List)) {
      if (raw is! Map) continue;
      final j = raw.cast<String, dynamic>();
      final tabsRaw = j['tabs'];
      final tabs = <TabDef>[];
      if (tabsRaw is List) {
        for (final t in tabsRaw) {
          if (t is Map && '${t['key'] ?? ''}'.isNotEmpty) {
            tabs.add(TabDef('${t['key']}', '${t['label'] ?? t['key']}'));
          }
        }
      }
      if (tabs.isEmpty) continue;
      final actionsRaw = j['actions'];
      final actions = <String>[
        if (actionsRaw is List)
          for (final a in actionsRaw)
            if ('$a'.trim().isNotEmpty && '$a' != '来源' && '$a' != '刷新' && '$a' != '发帖' && '$a' != '原站')
              '$a'
      ];
      out.add(SourceDef(
        key: '${j['key'] ?? ''}',
        name: '${j['name'] ?? j['key']}',
        group: '${j['group'] ?? '其他'}',
        desc: '${j['desc'] ?? ''}',
        layout: '${j['layout'] ?? 'poster'}',
        ratio: '${j['ratio'] ?? 'video'}',
        actions: actions.isEmpty ? const ['筛选', '收藏', '我的'] : actions,
        tabs: tabs,
      ));
    }
    return out;
  }

  Future<List<LocalDir>> localDirs() async {
    final data = await _getJson('/api/ls/dirs', timeout: const Duration(seconds: 20));
    if (data is! List) return const [];
    return data.whereType<Map>().map((e) => LocalDir.fromJson(e.cast<String, dynamic>())).toList();
  }

  Future<ListResult> localList({int page = 1, String cat = '', bool pref = false}) async {
    final path = '/api/ls/list?page=$page&size=20&cat=${Uri.encodeQueryComponent(cat)}${pref ? '&p=1' : ''}';
    final data = await _getJson(path);
    List raw = const [];
    if (data is Map && data['items'] is List) raw = data['items'] as List;
    final items = <MediaItem>[];
    for (final e in raw.whereType<Map>()) {
      final j = e.cast<String, dynamic>();
      items.add(MediaItem(
        id: '${j['id'] ?? ''}',
        title: '${j['title'] ?? ''}',
        cover: '/api/ls/poster?id=${j['id'] ?? ''}',
        src: 'local',
        type: 'video',
        duration: '${j['hms'] ?? j['duration'] ?? ''}',
      ));
    }
    final hasMore = items.length >= 20;
    return ListResult(items, hasMore);
  }

  /// 打开详情后预取 m3u8，提前建立连接；失败不影响页面。
  Future<void> prefetchPlaylist(String src, String id, {int ep = 1}) async {
    try {
      final r = await http.get(Uri.parse(m3u8Url(src, id, ep: ep)), headers: extraHeaders).timeout(const Duration(seconds: 8));
      if (r.statusCode >= 400) return;
    } catch (_) {
      // 预取失败不传播
    }
  }
}

class SubtitleCue {
  final double start;
  final double end;
  final String text;
  const SubtitleCue(this.start, this.end, this.text);
}

extension MediaHubApiSubtitles on MediaHubApi {
  /// AV 字幕：iOS 不支持 WebVTT <track> 时用接口时间轴在 Flutter 层叠加。
  Future<List<SubtitleCue>> avSubtitles(String id) async {
    try {
      final data = await MediaHubApi.instance._getJson(
        '/api/av/sub?id=${Uri.encodeQueryComponent(id)}',
        timeout: const Duration(seconds: 12),
      );
      if (data is! Map || data['cues'] is! List) return const [];
      final out = <SubtitleCue>[];
      for (final raw in (data['cues'] as List)) {
        if (raw is! Map) continue;
        final s = (raw['s'] as num?)?.toDouble() ?? 0;
        final e = (raw['e'] as num?)?.toDouble() ?? 0;
        final t = '${raw['t'] ?? ''}'.trim();
        if (t.isNotEmpty && e > s) out.add(SubtitleCue(s, e, t));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}

String? subtitleTextAt(List<SubtitleCue> cues, double seconds) {
  for (final c in cues) {
    if (seconds >= c.start && seconds < c.end) return c.text;
  }
  return null;
}

extension MediaHubGlobalApi on MediaHubApi {
  Future<List<Map<String, dynamic>>> aggFilters(String kind) async {
    try {
      final d = await _getJson('/api/agg/filters?kind=${Uri.encodeQueryComponent(kind)}', timeout: const Duration(seconds: 12));
      if (d is Map && d['sources'] is List) {
        return (d['sources'] as List).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<ListResult> aggList(String kind, {int page = 1, int size = 24, List<String>? filters}) async {
    var path = '/api/agg/list?kind=${Uri.encodeQueryComponent(kind)}&page=$page&size=$size';
    if (filters != null) {
      for (final f in filters) { path += '&f=${Uri.encodeQueryComponent(f)}'; }
    }
    final data = await MediaHubApi.instance._getJson(
      path,
      timeout: const Duration(seconds: 40),
    );
    final raw = (data is Map && data['items'] is List) ? data['items'] as List : const [];
    final items = raw
        .whereType<Map>()
        .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
    final more = data is Map ? (data['has_more'] == true || raw.length >= size) : raw.length >= size;
    return ListResult(items, more);
  }

  Future<ListResult> recFeed({int page = 1, int size = 20}) async {
    final data = await MediaHubApi.instance._getJson(
      '/api/rec/feed?page=$page&size=$size',
      timeout: const Duration(seconds: 30),
    );
    final raw = (data is Map && data['items'] is List) ? data['items'] as List : const [];
    final items = raw
        .whereType<Map>()
        .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
    return ListResult(items, items.isNotEmpty);
  }

  Future<List<Map<String, dynamic>>> searchSources() async {
    try {
      final data = await MediaHubApi.instance._getJson('/api/search/sources', timeout: const Duration(seconds: 10));
      if (data is Map && data['sources'] is List) {
        return (data['sources'] as List)
            .whereType<Map>()
            .map((e) => e.cast<String, dynamic>())
            .where((e) => '${e['key'] ?? ''}'.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const [
      {'key': 'hg', 'name': '黄果'},
      {'key': 'yg', 'name': '野果'},
      {'key': 'hv', 'name': '黄视频'},
      {'key': 'dy', 'name': '抖阴'},
      {'key': 'cos', 'name': 'Cosplay'},
      {'key': 'av', 'name': '本地AV'},
      {'key': 'tx', 'name': '糖心'},
    ];
  }

  Future<List<MediaItem>> search(String src, String q) async {
    final path = src == 'av'
        ? '/api/av/list?kind=all&page=1&q=${Uri.encodeQueryComponent(q)}'
        : '/api/s/search?src=${Uri.encodeQueryComponent(src)}&q=${Uri.encodeQueryComponent(q)}&page=1';
    final data = await MediaHubApi.instance._getJson(path, timeout: const Duration(seconds: 40));
    final raw = data is List ? data : (data is Map && data['items'] is List ? data['items'] as List : const []);
    return raw
        .whereType<Map>()
        .map((e) => MediaItem.fromJson(e.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<ListCenter> tasteList(String verdict, {int page = 1, int size = 60, String src = ''}) async {
    final q = '/api/taste/list?verdict=$verdict&page=$page&size=$size${src.isEmpty ? '' : '&src=${Uri.encodeQueryComponent(src)}'}';
    final data = await MediaHubApi.instance._getJson(q, timeout: const Duration(seconds: 20));
    final raw = data is Map && data['items'] is List ? data['items'] as List : const [];
    final items = raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    return ListCenter(items, int.tryParse('${(data is Map ? data['total'] : '') ?? items.length}') ?? items.length);
  }

  Future<List<Map<String, dynamic>>> subs() async {
    final data = await MediaHubApi.instance._getJson('/api/sub/list', timeout: const Duration(seconds: 20));
    final raw = data is List ? data : (data is Map && data['items'] is List ? data['items'] as List : const []);
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  Future<List<Map<String, dynamic>>> followList() async {
    final data = await MediaHubApi.instance._getJson('/api/follow/author/list', timeout: const Duration(seconds: 20));
    final raw = data is List ? data : (data is Map && data['items'] is List ? data['items'] as List : const []);
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  Future<List<Map<String, dynamic>>> jobs() async {
    final data = await MediaHubApi.instance._getJson('/api/jobs', timeout: const Duration(seconds: 20));
    final raw = data is List ? data : (data is Map && data['items'] is List ? data['items'] as List : const []);
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }
}

class ListCenter {
  final List<Map<String, dynamic>> items;
  final int total;
  const ListCenter(this.items, this.total);
}

class PlayInfo {
  final String url;
  final Map<String, String> headers;
  final String route; // direct | proxy | local
  const PlayInfo(this.url, this.headers, this.route);
}

extension MediaHubPlayInfoApi on MediaHubApi {
  /// 播放地址解析：非解密源直连 CDN + 携带必要请求头；解密源返回 NAS 代理地址。
  Future<PlayInfo> playInfo(String src, String id, {int ep = 1, String? epid, bool forceProxy = false, bool forceDirect = false}) async {
    try {
      final q = {
        'src': src,
        'id': id,
        'ep': '$ep',
        'fmt': 'json',
        if (epid != null && epid.isNotEmpty) 'epid': epid,
        if (forceProxy) 'force_proxy': '1',
        if (forceDirect) 'force_direct': '1',
      };
      final p = q.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');
      final d = await MediaHubApi.instance._getJson('/api/s/m3u8?$p', timeout: const Duration(seconds: 30));
      if (d is Map && d['url'] is String && '${d['url']}'.isNotEmpty) {
        var u = '${d['url']}';
        if (u.startsWith('/')) u = '${MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '')}$u';
        final hd = <String, String>{};
        if (d['headers'] is Map) {
          (d['headers'] as Map).forEach((k, v) => hd['$k'] = '$v');
        }
        return PlayInfo(u, hd, '${d['route'] ?? 'proxy'}');
      }
    } catch (_) {}
    return PlayInfo(MediaHubApi.playUrl(src, id, ep: ep), const {}, src == 'av' || src == 'local' ? 'local' : 'proxy');
  }
}

extension MediaHubManageApi on MediaHubApi {
  Future<dynamic> postJson(String path, Map<String, dynamic> body) async {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final r = await http
        .post(Uri.parse('$base$path'),
            headers: {...MediaHubApi.extraHeaders, 'Content-Type': 'application/json'},
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('HTTP ${r.statusCode}');
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<Map<String, dynamic>> srcAll() async {
    final d = await MediaHubApi.instance._getJson('/api/src/all', timeout: const Duration(seconds: 15));
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<void> toggleSrc(String key, bool enabled) => postJson('/api/src/toggle', {'key': key, 'enabled': enabled});

  Future<List<Map<String, dynamic>>> plugins() async {
    final d = await MediaHubApi.instance._getJson('/api/plugins/list', timeout: const Duration(seconds: 20));
    final raw = d is Map && d['plugins'] is List ? d['plugins'] as List : const [];
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  Future<void> togglePlugin(String key, bool enabled) => postJson('/api/plugins/enable', {'key': key, 'enabled': enabled});

  Future<String?> tasteState(String src, String vid) async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/taste/state?src=$src&vid=${Uri.encodeQueryComponent(vid)}', timeout: const Duration(seconds: 10));
      if (d is Map && d['v'] != null && '${d['v']}'.isNotEmpty) return '${d['v']}';
    } catch (_) {}
    return null;
  }

  Future<String?> tasteSet({
    required String src,
    required String vid,
    required String verdict,
    String title = '',
    String cover = '',
    String kind = '',
    String url = '',
  }) async {
    final d = await postJson('/api/taste/set', {
      'src': src,
      'vid': vid,
      'verdict': verdict,
      'title': title,
      'cover': cover,
      'kind': kind,
      'url': url,
    });
    if (d is Map && d['v'] != null && '${d['v']}'.isNotEmpty) return '${d['v']}';
    return null;
  }

  Future<ListResult> hjwAuthor(String aid, {int page = 1}) async {
    final d = await MediaHubApi.instance._getJson(
      '/api/s/list?src=hjw&kind=author&id=${Uri.encodeQueryComponent(aid)}&page=$page&meta=1',
      timeout: const Duration(seconds: 35),
    );
    final raw = d is Map && d['items'] is List ? d['items'] as List : const [];
    final items = raw.whereType<Map>().map((e) => MediaItem.fromJson(e.cast<String, dynamic>())).toList();
    return ListResult(items, items.length >= 20);
  }


  Future<List<Map<String, dynamic>>> tagList({String? src, int limit = 200}) async {
    try {
      final q = src != null && src.isNotEmpty ? '&src=${Uri.encodeQueryComponent(src)}' : '';
      final d = await MediaHubApi.instance._getJson('/api/tags/list?limit=$limit$q', timeout: const Duration(seconds: 25));
      final raw = d is Map && d['tags'] is List ? d['tags'] as List : const [];
      return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<MediaItem>> tagItems({required List<String> tags, String? src, String? excludeId, int limit = 120}) async {
    try {
      final q = StringBuffer('/api/tags/items?tags=${Uri.encodeQueryComponent(tags.join(','))}&limit=$limit');
      if (src != null && src.isNotEmpty) q.write('&src=${Uri.encodeQueryComponent(src)}');
      if (excludeId != null && excludeId.isNotEmpty) q.write('&exclude=${Uri.encodeQueryComponent(excludeId)}');
      final d = await MediaHubApi.instance._getJson(q.toString(), timeout: const Duration(seconds: 25));
      final raw = d is Map && d['items'] is List ? d['items'] as List : const [];
      return raw.whereType<Map>().map((e) => MediaItem.fromJson(e.cast<String, dynamic>())).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<MediaItem>> sRelated(String src, String id, {int limit = 12}) async {
    try {
      final d = await MediaHubApi.instance._getJson(
        '/api/s/related?src=${Uri.encodeQueryComponent(src)}&id=${Uri.encodeQueryComponent(id)}&limit=$limit',
        timeout: const Duration(seconds: 20),
      );
      final raw = d is List ? d : (d is Map && d['items'] is List ? d['items'] as List : const []);
      return raw.whereType<Map>().map((e) => MediaItem.fromJson(e.cast<String, dynamic>())).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<ListResult> sAuthor(String src, String name, {int page = 1}) async {
    final d = await MediaHubApi.instance._getJson(
      '/api/s/author?src=${Uri.encodeQueryComponent(src)}&name=${Uri.encodeQueryComponent(name)}&page=$page',
      timeout: const Duration(seconds: 30),
    );
    final raw = d is Map && d['items'] is List ? d['items'] as List : const [];
    final items = raw.whereType<Map>().map((e) => MediaItem.fromJson(e.cast<String, dynamic>())).toList();
    return ListResult(items, d is Map && d['has_more'] == true);
  }

  Future<List<Map<String, dynamic>>> galList() async {
    final d = await MediaHubApi.instance._getJson('/api/gal/list', timeout: const Duration(seconds: 20));
    final raw = d is List ? d : const [];
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  Future<List<Map<String, dynamic>>> galVideos(int gid) async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/gal/videos?g=$gid', timeout: const Duration(seconds: 15));
      if (d is List) return d.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) {}
    return const [];
  }

  Future<List<Map<String, dynamic>>> washList() async {
    final d = await MediaHubApi.instance._getJson('/api/av/washlist', timeout: const Duration(seconds: 20));
    final raw = d is Map && d['items'] is List ? d['items'] as List : const [];
    return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }
}

extension MediaHubT98Api on MediaHubApi {
  Future<List<Map<String, dynamic>>> t98Boards() async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/98t/boards', timeout: const Duration(seconds: 15));
      if (d is List) return d.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) {}
    return const [];
  }

  Future<ListResult> t98Board(int fid, {int page = 1}) async {
    final d = await MediaHubApi.instance._getJson('/api/98t/board?fid=$fid&page=$page', timeout: const Duration(seconds: 35));
    final raw = d is List ? d : (d is Map && d['items'] is List ? d['items'] as List : const []);
    final items = raw.whereType<Map>().map((e) {
      final j = e.cast<String, dynamic>();
      return MediaItem(
        id: '${j['tid'] ?? ''}',
        title: '${j['title'] ?? ''}',
        cover: '/api/98t/cover?tid=${j['tid'] ?? ''}',
        src: '98t',
        type: 'thread',
        author: '${j['author'] ?? ''}',
        desc: '${j['desc'] ?? ''}',
        sub: '${j['nimg'] ?? 0} 图',
      );
    }).where((e) => e.id.isNotEmpty).toList();
    return ListResult(items, items.length >= 20);
  }

  Future<ListResult> t98Author(String uid, {int page = 1}) async {
    final d = await MediaHubApi.instance._getJson('/api/98t/author?uid=${Uri.encodeQueryComponent(uid)}&page=$page', timeout: const Duration(seconds: 35));
    final raw = d is Map && d['items'] is List ? d['items'] as List : const [];
    final items = raw.whereType<Map>().map((e) {
      final j = e.cast<String, dynamic>();
      return MediaItem(
        id: '${j['tid'] ?? j['id'] ?? ''}',
        title: '${j['title'] ?? ''}',
        cover: '${j['cover'] ?? '/api/98t/cover?tid=${j['tid'] ?? ''}'}',
        src: '98t',
        type: 'thread',
        sub: '${j['replies'] ?? 0} 回复',
      );
    }).where((e) => e.id.isNotEmpty).toList();
    final author = d is Map && d['author'] is Map ? d['author'] as Map : const {};
    final openable = author['openable'] != false;
    return ListResult(items, openable && items.length >= 20);
  }

  Future<Map<String, dynamic>> t98Thread(String tid) async {
    final d = await MediaHubApi.instance._getJson('/api/98t/thread?tid=${Uri.encodeQueryComponent(tid)}', timeout: const Duration(seconds: 35));
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }
}

extension MediaHubBridgeApi on MediaHubApi {
  Future<Map<String, dynamic>> bridgeSources() async {
    final d = await MediaHubApi.instance._getJson('/api/bridge/sources', timeout: const Duration(seconds: 15));
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> bridgeStart(String keyword, List<String> sources) async {
    final d = await postJson('/api/bridge/start', {'keyword': keyword, 'sources': sources});
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> bridgePoll(String qid, int since) async {
    final d = await MediaHubApi.instance._getJson('/api/bridge/poll?qid=${Uri.encodeQueryComponent(qid)}&since=$since&wait=1200', timeout: const Duration(seconds: 20));
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<void> bridgeCancel(String qid) async {
    try {
      await postJson('/api/bridge/cancel', {'qid': qid});
    } catch (_) {}
  }
}

extension MediaHubActionsApi on MediaHubApi {
  Future<void> jobsRetry({String? src, String? vid, List<int> ids = const [], bool force = false}) async {
    final body = <String, dynamic>{};
    if (src != null) body['src'] = src;
    if (vid != null) body['vid'] = vid;
    if (ids.isNotEmpty) body['ids'] = ids;
    if (force) body['force'] = true;
    await postJson('/api/jobs/retry', body);
  }

  Future<void> jobsDelete(List<int> ids) async {
    await postJson('/api/jobs/delete', {'ids': ids});
  }

  Future<void> subRemove(String src, String vid) async {
    await postJson('/api/sub/remove', {'src': src, 'vid': vid});
  }

  Future<Map<String, dynamic>> subCheck() async {
    final d = await postJson('/api/sub/check', {'dry_run': false});
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> dlqStatus() async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/dlq/status', timeout: const Duration(seconds: 10));
      return d is Map ? [d.cast<String, dynamic>()] : const [];
    } catch (_) { return const []; }
  }

  Future<void> washScan() async { await postJson('/api/av/washscan', {}); }
  Future<Map<String, dynamic>> washOne(int id) async {
    final d = await postJson('/api/av/wash', {'id': id});
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> filters() async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/filters/list', timeout: const Duration(seconds: 15));
      final raw = d is List
          ? d
          : (d is Map && d['rules'] is List
              ? d['rules'] as List
              : (d is Map && d['items'] is List ? d['items'] as List : const []));
      return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) { return const []; }
  }

  Future<Map<String, dynamic>> filterAdd(Map<String, dynamic> r) async {
    final d = await postJson('/api/filters/add', r);
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
  }

  Future<void> filterRemove(int id) async { await postJson('/api/filters/remove', {'id': id}); }

  Future<void> followToggle({required String src, required String aid, String name = ''}) async {
    await postJson('/api/follow/author/toggle', {'src': src, 'aid': aid, 'name': name});
  }

  Future<List<Map<String, dynamic>>> coreLedger() async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/core/ledger?limit=100', timeout: const Duration(seconds: 15));
      final raw = d is Map && d['items'] is List ? d['items'] as List : (d is List ? d : const []);
      return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) { return const []; }
  }
}

extension MediaHubDownloadSubApi on MediaHubApi {
  Future<void> sDownload({required String src, required String id, required String title, required List<Map<String, dynamic>> eps}) async {
    await postJson('/api/s/download', {'src': src, 'id': id, 'title': title, 'eps': eps});
  }

  Future<void> subAdd({required String src, required String vid, required String title}) async {
    await postJson('/api/sub/add', {'src': src, 'vid': vid, 'title': title});
  }

  Future<bool> isSubbed(String src, String vid) async {
    try {
      final rows = await subs();
      return rows.any((r) => '${r['src']}' == src && '${r['vid']}' == vid);
    } catch (_) { return false; }
  }
}

extension MediaHubT98CrawlApi on MediaHubApi {
  Future<void> t98Crawl(String tid) async {
    await postJson('/api/98t/crawl?tid=${Uri.encodeQueryComponent(tid)}', {});
  }

  Future<Map<String, dynamic>> t98CrawlStatus(String tid) async {
    try {
      final d = await MediaHubApi.instance._getJson('/api/98t/crawl_status?tid=${Uri.encodeQueryComponent(tid)}', timeout: const Duration(seconds: 15));
      return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
    } catch (_) { return <String, dynamic>{}; }
  }
}

extension MediaHubAuthorCrawlApi on MediaHubApi {
  Future<void> t98CrawlAuthor(String uid, int limit) async {
    await postJson('/api/98t/author_crawl', {'uid': uid, 'limit': limit});
  }

  Future<void> hjwCrawlAuthor(String aid, int limit) async {
    await postJson('/api/hjw/crawl_author', {'aid': aid, 'limit': limit});
  }
}
