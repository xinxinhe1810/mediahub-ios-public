import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/sources.dart';
import '../models/local_dir.dart';
import '../models/models.dart';
import '../services/client_resolver.dart';
import '../services/reason_text.dart';
import '../services/route_ranker.dart';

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

  /// 把任意外链图片包装成服务端代理地址（用于直连失败回退 / 需要 Referer 的源）。
  static String proxyImageUrl(String u) {
    final s = u.trim();
    if (s.isEmpty) return '';
    if (localImageRoute(s).isNotEmpty) return imageUrl(s);
    if (s.contains('/api/s/img?') || s.contains('/api/plugins/img?') || s.contains('/api/av/img?') || s.contains('/api/tx/cover?') || s.contains('/api/98t/')) {
      return imageUrl(s);
    }
    final full = imageUrl(s);
    return '$_base/api/s/img?u=${Uri.encodeQueryComponent(full)}';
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

  /// 封面地址统一规则（对齐 Web src/api.js coverUrl）：
  /// /app/ 旧路径当空；tx/dy 按 id 现取；占位图当空（hjw 用本地首图）；内网绝对 /api/ 剥成站内路径；
  /// /api/s/img 或 /api/img 缺 w 时补缩略宽度；av/local/gal 直接返回；其余外链包 /api/img 代理。
  static String coverUrl(String src, dynamic item, {int w = 400}) {
    final width = w > 0 ? w : 400;
    String coverRaw = '';
    String idRaw = '';
    if (item is MediaItem) {
      coverRaw = item.cover;
      idRaw = item.id;
    } else if (item is Map) {
      coverRaw = '${item['cover'] ?? ''}';
      idRaw = '${item['id'] ?? ''}';
    }
    var c = coverRaw.trim();
    final id = idRaw.trim();
    if (c.startsWith('/app/')) c = '';
    if (src == 'tx' && id.isNotEmpty) {
      return imageUrl('/api/tx/cover?id=${Uri.encodeComponent(id)}&w=$width');
    }
    if (src == 'dy' && id.isNotEmpty) {
      return imageUrl('/api/dy/cover?id=${Uri.encodeComponent(id)}');
    }
    if (RegExp(r'social-default\.jpg|/static/placeholder\.svg|/api/plugins/media/hjw/[^/?#]+/0(?:[?#]|$)', caseSensitive: false).hasMatch(c)) {
      c = '';
    }
    if (c.isEmpty && src == 'hjw' && id.isNotEmpty) {
      return imageUrl('/api/hjw/limg?id=${Uri.encodeComponent(id)}&i=0');
    }
    if (c.isEmpty) return '';
    final lower = c.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      try {
        final u = Uri.parse(c);
        if (u.path.startsWith('/api/')) {
          c = '${u.path}${u.hasQuery ? '?${u.query}' : ''}';
        }
      } catch (_) {}
    }
    if (c.startsWith('/')) {
      var out = c;
      if ((out.startsWith('/api/s/img') || out.startsWith('/api/img')) && !RegExp(r'[?&]w=').hasMatch(out)) {
        out += '${out.contains('?') ? '&' : '?'}w=$width';
      }
      return imageUrl(out);
    }
    if (src == 'av' || src == 'local' || src == 'gal') return imageUrl(c);
    return '$_base/api/img?src=${Uri.encodeQueryComponent(src)}&u=${Uri.encodeQueryComponent(c)}&w=$width';
  }

  /// 同步查询内存 playInfo 缓存（与 playInfo key 规则完全一致，不触发网络/磁盘刷新）。
  static PlayInfo? cachedPlayInfo(
    String src,
    String id, {
    int ep = 1,
    String? epid,
    bool forceProxy = false,
    bool forceDirect = false,
    bool forceClient = false,
  }) =>
      MediaHubPlayInfoApi.cachedPlayInfo(src, id,
          ep: ep,
          epid: epid,
          forceProxy: forceProxy,
          forceDirect: forceDirect,
          forceClient: forceClient);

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
  static final Map<String, int> _imgRouteExp = {};
  static final Map<String, bool> _imgWebviewCache = {};
  static final Map<String, int> _imgWebviewExp = {};
  static final Map<String, int> _imgFallbackHits = {};
  static final Map<String, Future<Map<String, String>>> _routeInflight = {};
  static const int routeTtlMs = 10 * 60 * 1000;
  static const int routeFailTtlMs = 60 * 1000;
  static const int imageFallbackTtlMs = 30 * 1000;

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

  static void clearImageRouteCache(String src) {
    _imgRouteCache.remove(src);
    _imgRouteExp.remove(src);
    _imgWebviewCache.remove(src);
    _imgWebviewExp.remove(src);
    _imgFallbackHits.remove(src);
  }

  /// 图片直连失败：连续 2 次才熔断降级为 proxy，TTL 30s 到期重新探测；不永久改路由。
  static void noteImageFallback(String src) {
    if (src.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _imgRouteExp[src] ?? 0;
    final hits = (now < last ? (_imgFallbackHits[src] ?? 0) : 0) + 1;
    _imgFallbackHits[src] = hits;
    if (hits >= 2) {
      _imgRouteCache[src] = 'proxy';
      _imgRouteExp[src] = now + imageFallbackTtlMs;
    } else {
      // 记录失败窗口，但不锁定路由
      _imgRouteExp[src] = now + imageFallbackTtlMs;
    }
  }

  /// 上报实际线路耗时，后端据此按源选最快 CDN/代理。
  Future<void> reportRoute(String src, String kind, String route, int ms, bool ok, {Map<String, dynamic>? extra}) async {
    if (src.isEmpty || route.isEmpty) return;
    try {
      final uri = Uri.parse('$baseUrl/api/net/report');
      final body = <String, dynamic>{'src': src, 'kind': kind, 'route': route, 'ms': ms, 'ok': ok};
      if (extra != null) body.addAll(extra);
      await http.post(uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body))
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// 图片最终失败（解码失败 + WebView 兜底也失败）的一次性匿名上报：
  /// 只发 src/route/status/kind/url 技术字段，不带任何用户/设备信息，失败静默。
  Future<void> imgErrorReport({required String src, required String route, required String status, required String url, String kind = 'ios'}) async {
    if (url.trim().isEmpty) return;
    try {
      final uri = Uri.parse('$baseUrl/api/img/err');
      final body = <String, dynamic>{
        'src': src,
        'route': route,
        'status': status,
        'kind': kind,
        'url': url.length > 400 ? url.substring(0, 400) : url,
      };
      await http.post(uri, headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
          .timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  /// /api/net/route 合并请求 + in-flight 去重：同一源并发只发一次。
  static Future<Map<String, String>> _loadRouteInfo(String src) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hasImg = _imgRouteCache.containsKey(src) && now < (_imgRouteExp[src] ?? 0);
    final hasWv = _imgWebviewCache.containsKey(src) && now < (_imgWebviewExp[src] ?? 0);
    if (hasImg && hasWv) {
      return {'img': _imgRouteCache[src]!, 'img_webview': '${_imgWebviewCache[src]}'};
    }
    final pending = _routeInflight[src];
    if (pending != null) return pending;
    final fut = () async {
      try {
        final d = await MediaHubApi.instance._getJson(
            '/api/net/route?src=${Uri.encodeQueryComponent(src)}',
            timeout: const Duration(seconds: 6));
        var r = 'proxy';
        var w = false;
        if (d is Map) {
          final v = '${d['img'] ?? 'proxy'}';
          if (v == 'direct' || v == 'local') r = v;
          w = d['img_webview'] == true;
        }
        final t = DateTime.now().millisecondsSinceEpoch;
        _imgRouteCache[src] = r;
        _imgRouteExp[src] = t + routeTtlMs;
        _imgWebviewCache[src] = w;
        _imgWebviewExp[src] = t + routeTtlMs;
        return {'img': r, 'img_webview': '$w'};
      } catch (_) {
        final t = DateTime.now().millisecondsSinceEpoch;
        final r = _imgRouteCache[src] ?? 'proxy';
        _imgRouteCache[src] = r;
        _imgRouteExp[src] = t + routeFailTtlMs;
        final w = _imgWebviewCache[src] ?? false;
        _imgWebviewCache[src] = w;
        _imgWebviewExp[src] = t + routeFailTtlMs;
        return {'img': r, 'img_webview': '$w'};
      } finally {
        _routeInflight.remove(src);
      }
    }();
    _routeInflight[src] = fut;
    return fut;
  }

  Future<String> imageRoute(String src, String url) async {
    final local = localImageRoute(url);
    if (local.isNotEmpty) return local;
    if (src.isEmpty) return 'proxy';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_imgRouteCache.containsKey(src) && now < (_imgRouteExp[src] ?? 0)) {
      return _imgRouteCache[src]!;
    }
    final info = await _loadRouteInfo(src);
    final v = info['img'] ?? 'proxy';
    return (v == 'direct' || v == 'local') ? v : 'proxy';
  }

  /// 只有后端显式配置允许的源才启用 WebView 图片兜底，默认不启用。
  Future<bool> imageWebviewAllowed(String src) async {
    if (src.isEmpty) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_imgWebviewCache.containsKey(src) && now < (_imgWebviewExp[src] ?? 0)) {
      return _imgWebviewCache[src] ?? false;
    }
    final info = await _loadRouteInfo(src);
    return info['img_webview'] == 'true';
  }

  Future<dynamic> _getJson(String path, {Duration timeout = const Duration(seconds: 30)}) async {
    final r = await http.get(Uri.parse('$_base$path'), headers: extraHeaders).timeout(timeout);
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw Exception('HTTP ${r.statusCode}');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<ListResult> list(String src, String kind, {int page = 1, Map<String, String> extra = const {}}) async {
    var path = '/api/s/list?src=${Uri.encodeQueryComponent(src)}'
        '&kind=${Uri.encodeQueryComponent(kind)}&page=$page&meta=1';
    // v4.3: 二级分类筛选参数（id / cats 等），默认不传，保持原列表行为
    for (final e in extra.entries) {
      if (e.value.isEmpty) continue;
      path += '&${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}';
    }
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
    final reason = data is Map ? '${data['reason'] ?? ''}'.trim() : '';
    final notice = data is Map ? '${data['notice'] ?? ''}'.trim() : '';
    return ListResult(items, hasMore,
        reason: reason,
        notice: notice,
        fetching: data is Map && data['fetching'] == true,
        retryable: data is Map && data['retryable'] == true);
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

  /// 详情短 TTL 缓存（进程内）：推荐流已解析的 detail 直接被详情页复用，进详情不再回源。
  static final Map<String, ({MediaDetail detail, int exp})> _detailCache = {};
  static const int detailCacheTtlMs = 2 * 60 * 1000;
  static const int _detailCacheMax = 32;

  /// 测试/切换线路等需要强制回源时清理。
  static void clearDetailCache() => _detailCache.clear();

  Future<MediaDetail> detail(String src, String id, {bool refresh = false}) async {
    final key = '$src|$id';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!refresh) {
      final hit = _detailCache[key];
      if (hit != null && now < hit.exp) {
        _detailCache.remove(key);
        _detailCache[key] = hit; // LRU 触达
        return hit.detail;
      }
    }
    final data = await _getJson(
      '/api/s/detail?src=${Uri.encodeQueryComponent(src)}&id=${Uri.encodeQueryComponent(id)}',
      timeout: const Duration(seconds: 40),
    );
    if (data is! Map) throw Exception('详情格式异常');
    final d = MediaDetail.fromJson(data.cast<String, dynamic>());
    _detailCache.remove(key);
    _detailCache[key] = (detail: d, exp: DateTime.now().millisecondsSinceEpoch + detailCacheTtlMs);
    while (_detailCache.length > _detailCacheMax) {
      _detailCache.remove(_detailCache.keys.first);
    }
    return d;
  }

  static List<String> _strList(dynamic raw) =>
      raw is List ? raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList() : const [];

  static Map<String, List<String>> _strListMap(dynamic raw) {
    final out = <String, List<String>>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        final list = _strList(v);
        if (list.isNotEmpty) out['$k'] = list;
      });
    }
    return out;
  }

  static int _navRank(String key, List<String> order) {
    final i = order.indexOf(key);
    return i < 0 ? 999 : i;
  }

  Future<Map<String, dynamic>> fetchNavConfig() async {
    try {
      final d = await _getJson('/api/nav/config', timeout: const Duration(seconds: 8));
      if (d is Map && d['config'] is Map) return (d['config'] as Map).cast<String, dynamic>();
    } catch (_) {
      // 旧后端没有该接口 / 请求失败：退回原行为，不报错
    }
    return const <String, dynamic>{};
  }

  Future<List<SourceDef>> fetchUiSources() async {
    final data = await _getJson('/api/s/ui', timeout: const Duration(seconds: 10));
    if (data is! Map || data['sources'] is! List) return const [];
    final navCfg = await fetchNavConfig();
    final hiddenNav = _strList(navCfg['hidden_nav']).toSet();
    final hiddenGroups = _strList(navCfg['hidden_groups']).toSet();
    final groupOrder = _strList(navCfg['group_order']);
    final itemOrder = _strListMap(navCfg['item_order']);
    final tabsCfg = _strListMap(navCfg['tabs']);
    final hiddenTabs = _strListMap(navCfg['hidden_tabs']);
    final out = <SourceDef>[];
    for (final raw in (data['sources'] as List)) {
      if (raw is! Map) continue;
      final j = raw.cast<String, dynamic>();
      final srcKey = '${j['key'] ?? ''}';
      final tabsRaw = j['tabs'];
      var tabs = <TabDef>[];
      if (tabsRaw is List) {
        for (final t in tabsRaw) {
          if (t is Map && '${t['key'] ?? ''}'.isNotEmpty) {
            tabs.add(TabDef('${t['key']}', '${t['label'] ?? t['key']}'));
          }
        }
      }
      // 后台 config.tabs[src] 排序：先按配置顺序，未列出的保持原顺序排后
      final wantTabs = tabsCfg[srcKey] ?? const <String>[];
      if (wantTabs.isNotEmpty && tabs.isNotEmpty) {
        final byKey = {for (final t in tabs) t.key: t};
        final ordered = <TabDef>[];
        for (final k in wantTabs) {
          final hit = byKey.remove(k);
          if (hit != null) ordered.add(hit);
        }
        ordered.addAll(byKey.values);
        tabs = ordered;
      }
      // hidden_tabs[src] 移除被隐藏 tab
      final hide = hiddenTabs[srcKey] ?? const <String>[];
      if (hide.isNotEmpty) tabs = tabs.where((t) => !hide.contains(t.key)).toList();
      // 本地短片：后端 /api/ls/list 无时间排序，'最近入库' 无意义，始终丢弃
      if (srcKey == 'local') tabs = tabs.where((t) => t.key != 'inc').toList();
      if (tabs.isEmpty) continue;
      final actionsRaw = j['actions'];
      final actions = <String>[
        if (actionsRaw is List)
          for (final a in actionsRaw)
            if ('$a'.trim().isNotEmpty && '$a' != '来源' && '$a' != '刷新' && '$a' != '发帖' && '$a' != '原站')
              '$a'
      ];
      if (hiddenNav.contains(srcKey)) continue;
      final group = '${j['group'] ?? '其他'}';
      if (hiddenGroups.contains(group)) continue;
      out.add(SourceDef(
        key: srcKey,
        name: '${j['name'] ?? j['key']}',
        group: group,
        desc: '${j['desc'] ?? ''}',
        layout: '${j['layout'] ?? 'poster'}',
        ratio: '${j['ratio'] ?? 'video'}',
        actions: actions.isEmpty ? const ['筛选', '收藏', '我的'] : actions,
        tabs: tabs,
      ));
    }
    if (out.length < 2) return out;
    final indexed = out.asMap().entries.toList();
    indexed.sort((ea, eb) {
      final a = ea.value;
      final b = eb.value;
      final g = _navRank(a.group, groupOrder).compareTo(_navRank(b.group, groupOrder));
      if (g != 0) return g;
      final want = itemOrder[a.group] ?? const <String>[];
      final r = _navRank(a.key, want).compareTo(_navRank(b.key, want));
      if (r != 0) return r;
      return ea.key.compareTo(eb.key);
    });
    return [for (final e in indexed) e.value];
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
    final total = data is Map ? int.tryParse('${data['total'] ?? ''}') : null;
    // v5.6: 有 total 时按 total 判断是否还有下一页，避免末页不足 20 条被当成没有更多。
    final hasMore = total != null ? page * 20 < total : items.length >= 20;
    return ListResult(items, hasMore);
  }

  /// 打开详情后预取 playInfo（url/headers/route），写入客户端 LRU；失败不影响页面。
  /// v4.6: 支持 epid / 手动线路参数，保证与 PlayerPage 的 playInfo 缓存 key 一致，点播放不重复回源。
  Future<PlayInfo?> prefetchPlaylist(
    String src,
    String id, {
    int ep = 1,
    String? epid,
    bool forceProxy = false,
    bool forceDirect = false,
    bool forceClient = false,
  }) async {
    try {
      return await MediaHubApi.instance.playInfo(src, id,
          ep: ep,
          epid: epid,
          forceProxy: forceProxy,
          forceDirect: forceDirect,
          forceClient: forceClient);
    } catch (_) {
      // 预取失败不传播
      return null;
    }
  }

  /// /api/taste/bans 的 60s 内存缓存（按 baseUrl 隔离）；列表翻页/搜索短时间多次调用只打一次网络。
  static Set<String>? _tasteBansCache;
  static DateTime? _tasteBansAt;
  static String _tasteBansBase = '';

  @visibleForTesting
  static void clearTasteBansCache() {
    _tasteBansCache = null;
    _tasteBansAt = null;
    _tasteBansBase = '';
  }

  /// 解析一条 ban：兼容 `"src|vid"`（后端实际返回）、`"src/id"` 字符串与 `{src, vid/id}` map。
  /// 统一输出 `canonicalSrc(src)/id`，与调用方匹配规则一致（t98 → 98t）。
  static String? _parseBanEntry(dynamic e) {
    if (e is Map) {
      final src = '${e['src'] ?? ''}'.trim();
      final id = '${e['vid'] ?? e['id'] ?? ''}'.trim();
      if (src.isEmpty || id.isEmpty) return null;
      return '${canonicalSrc(src)}/$id';
    }
    final s = '$e'.trim();
    if (s.isEmpty) return null;
    final pipe = s.indexOf('|');
    if (pipe > 0 && pipe < s.length - 1) {
      final src = s.substring(0, pipe).trim();
      final id = s.substring(pipe + 1).trim();
      if (src.isEmpty || id.isEmpty) return null;
      return '${canonicalSrc(src)}/$id';
    }
    final slash = s.indexOf('/');
    if (slash > 0 && slash < s.length - 1) {
      final src = s.substring(0, slash).trim();
      final id = s.substring(slash + 1).trim();
      if (src.isEmpty || id.isEmpty) return null;
      return '${canonicalSrc(src)}/$id';
    }
    return s;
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
  if (cues.isEmpty) return null;
  // 字幕按 start 升序：二分定位后检查相邻项，避免每个 position tick 全量扫描
  var lo = 0;
  var hi = cues.length - 1;
  var idx = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (cues[mid].start <= seconds) {
      idx = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (idx >= 0) {
    final c = cues[idx];
    if (seconds >= c.start && seconds < c.end) return c.text;
    if (idx + 1 < cues.length) {
      final n = cues[idx + 1];
      if (seconds >= n.start && seconds < n.end) return n.text;
    }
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
    final reason = data is Map ? '${data['reason'] ?? ''}'.trim() : '';
    final notice = data is Map ? '${data['notice'] ?? ''}'.trim() : '';
    return ListResult(items, more,
        reason: reason,
        notice: notice,
        fetching: data is Map && data['fetching'] == true,
        retryable: data is Map && data['retryable'] == true);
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
      {'key': 'ht', 'name': '黄桃'},
      {'key': 'tx', 'name': '糖心'},
      {'key': 'caoliu', 'name': '草榴'},
      {'key': 'cg', 'name': '51吃瓜'},
      {'key': 'dsd', 'name': '懂色帝'},
      {'key': 'hjw', 'name': '海角'},
      {'key': 'mds', 'name': '每日大赛'},
      {'key': 'mhxs', 'name': '漫画小说'},
      {'key': 't98', 'name': '98堂'},
      {'key': 'xv', 'name': 'sexvid'},
      {'key': 'av', 'name': '本地AV'},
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

  /// /api/taste/bans：被「不喜欢」屏蔽的条目，返回 `canonicalSrc/id` 集合；失败静默空集。
  Future<Set<String>> tasteBans({bool refresh = false}) async {
    final now = DateTime.now();
    final cached = MediaHubApi._tasteBansCache;
    final at = MediaHubApi._tasteBansAt;
    if (!refresh &&
        cached != null &&
        MediaHubApi._tasteBansBase == MediaHubApi.baseUrl &&
        at != null &&
        now.difference(at) < const Duration(seconds: 60)) {
      return cached;
    }
    try {
      final d = await MediaHubApi.instance._getJson('/api/taste/bans', timeout: const Duration(seconds: 3));
      final raw = d is Map ? (d['items'] ?? d['bans'] ?? d['list'] ?? const []) : d;
      final out = <String>{};
      if (raw is List) {
        for (final e in raw) {
          final k = MediaHubApi._parseBanEntry(e);
          if (k != null) out.add(k);
        }
      }
      MediaHubApi._tasteBansCache = out;
      MediaHubApi._tasteBansAt = now;
      MediaHubApi._tasteBansBase = MediaHubApi.baseUrl;
      return out;
    } catch (_) {
      return <String>{};
    }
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

/// 播放地址解析失败（带具体原因，供播放器展示，不再一律「线路解析失败」）。
class PlayResolveException implements Exception {
  final String reason;
  final String notice;
  const PlayResolveException(this.reason, this.notice);
  @override
  String toString() => 'PlayResolveException($reason): $notice';
}

extension MediaHubPlayInfoApi on MediaHubApi {
  static final Map<String, ({PlayInfo info, int exp})> _cache = {};
  static final Map<String, Future<PlayInfo>> _inFlight = {};
  static const int _ttlMs = 8 * 60 * 1000;
  static const int _maxEntries = 64;

  /// 同步查询内存 playInfo 缓存：key 规则与 playInfo 完全一致，不触发网络/磁盘刷新。
  static PlayInfo? cachedPlayInfo(
    String src,
    String id, {
    int ep = 1,
    String? epid,
    bool forceProxy = false,
    bool forceDirect = false,
    bool forceClient = false,
  }) {
    final key = '$src|$id|$ep|${epid ?? ''}|${forceProxy ? 1 : 0}|${forceDirect ? 1 : 0}|${forceClient ? 1 : 0}';
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _cache[key];
    if (hit == null) return null;
    if (now >= hit.exp) {
      _cache.remove(key);
      return null;
    }
    return hit.info;
  }

  /// 磁盘缓存：命中后秒开并后台刷新，重启 App 仍可用。
  /// TTL 可配（默认 15 分钟）；dy 链接寿命短，磁盘只用短 TTL。
  static int diskTtlMs = 15 * 60 * 1000;
  static int dyDiskTtlMs = 60 * 1000;
  static const String _prefKey = 'mh_playinfo_disk_v1';
  static SharedPreferences? _prefs;
  static bool _diskLoaded = false;
  static Future<void>? _saving;
  static int _clearGen = 0;
  // key -> {url, headers, route, exp}
  static final Map<String, Map<String, dynamic>> _disk = {};

  static void clearCache() {
    _cache.clear();
    _inFlight.clear();
    _disk.clear();
    _diskLoaded = false;
    _prefs = null;
    _saving = null;
    final gen = ++_clearGen;
    // 清磁盘为 best-effort：若期间已有新数据写入（gen 变化）则不删，避免清掉新缓存。
    unawaited(() async {
      try {
        final sp = await SharedPreferences.getInstance();
        if (gen == _clearGen && _cache.isEmpty && _disk.isEmpty && _saving == null) {
          await sp.remove(_prefKey);
        }
      } catch (_) {}
    }());
  }

  /// 仅清内存（模拟 App 重启：磁盘内容保留，下次 ensureLoaded 重新读盘；测试用）。
  static void clearMemoryCache() {
    _cache.clear();
    _inFlight.clear();
    _disk.clear();
    _diskLoaded = false;
    _prefs = null;
  }

  /// 等待最后一次落盘完成（测试/退出前用；正常播放不等待）。
  static Future<void> flushPendingWrites() async {
    final s = _saving;
    if (s != null) {
      try { await s; } catch (_) {}
    }
  }

  /// App 启动时调用一次：把磁盘缓存读入内存（之后 playInfo 可同步命中）。
  static Future<void> ensureLoaded() => _ensureDiskLoaded();

  static Future<void> _ensureDiskLoaded() async {
    if (_diskLoaded) return;
    _diskLoaded = true;
    final gen = _clearGen;
    try {
      final sp = await SharedPreferences.getInstance();
      if (gen != _clearGen) return;
      _prefs = sp;
      final raw = sp.getString(_prefKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map && !_disk.containsKey('$k')) {
              _disk['$k'] = v.cast<String, dynamic>();
            }
          });
        }
      }
    } catch (_) {
      // 读盘失败不影响播放
    }
  }

  static PlayInfo? _diskHit(String key, int now) {
    final m = _disk[key];
    if (m == null) return null;
    final url = '${m['url'] ?? ''}';
    final exp = int.tryParse('${m['exp'] ?? 0}') ?? 0;
    if (url.isEmpty || exp <= now) {
      _disk.remove(key);
      return null;
    }
    final hd = <String, String>{};
    if (m['headers'] is Map) {
      (m['headers'] as Map).forEach((k, v) => hd['$k'] = '$v');
    }
    return PlayInfo(url, hd, '${m['route'] ?? 'proxy'}');
  }

  static Future<void> _persist() async {
    try {
      final sp = _prefs ?? await SharedPreferences.getInstance();
      _prefs = sp;
      await sp.setString(_prefKey, jsonEncode(_disk));
    } catch (_) {
      // 写盘失败静默忽略，播放不受影响
    }
  }

  static int _diskTtlFor(String src) => src == 'dy' ? dyDiskTtlMs : diskTtlMs;

  /// 播放地址解析（v4.2）：
  /// 1. 同键并发去重（in-flight dedup），预热/详情/播放器不重复发请求；
  /// 2. 非代理且非本地源优先尝试客户端声明式直连解析（减轻 NAS 负载），失败无感回退 NAS；
  /// 3. 缓存有效期跟随服务端 expires_at（留 15s 余量）或规则 ttlSec；
  /// 4. v4.8: 内存未命中时读磁盘缓存，命中立即返回并后台静默刷新。
  /// [preferRoute]：同源上次成功线路（client/direct/proxy），软优先：先按它解析，
  /// 失败（超时/异常/无可播）自动回退原测速排序逻辑；不写入缓存 key（结果可复用）。
  Future<PlayInfo> playInfo(String src, String id, {int ep = 1, String? epid, bool forceProxy = false, bool forceDirect = false, bool forceClient = false, String? preferRoute, bool forceRefresh = false}) async {
    final key = '$src|$id|$ep|${epid ?? ''}|${forceProxy ? 1 : 0}|${forceDirect ? 1 : 0}|${forceClient ? 1 : 0}';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (forceRefresh) {
      _cache.remove(key);
      _disk.remove(key);
    }
    final hit = _cache[key];
    if (hit != null && now < hit.exp) {
      _cache.remove(key);
      _cache[key] = hit; // LRU 触达
      return hit.info;
    }
    if (!_diskLoaded) {
      // 启动时 main() 已 ensureLoaded；此处兜底异步加载，不阻塞首帧/播放。
      unawaited(_ensureDiskLoaded());
    }
    final mem = _cache[key];
    if (mem != null && now < mem.exp) {
      _cache.remove(key);
      _cache[key] = mem;
      return mem.info;
    }
    final diskInfo = forceRefresh ? null : _diskHit(key, now);
    if (diskInfo != null) {
      final dExp = int.tryParse('${_disk[key]?['exp'] ?? 0}') ?? now;
      _cache.remove(key);
      _cache[key] = (info: diskInfo, exp: dExp);
      while (_cache.length > _maxEntries) {
        _cache.remove(_cache.keys.first);
      }
      // 命中磁盘：先秒开，再后台刷新（不阻塞 UI，失败静默保留旧值）
      unawaited(() async {
        try {
          await _resolvePlayInfo(key, src, id, ep: ep, epid: epid, forceProxy: forceProxy, forceDirect: forceDirect, forceClient: forceClient, preferRoute: preferRoute);
        } catch (_) {}
      }());
      return diskInfo;
    }
    final pending = _inFlight[key];
    if (pending != null) return pending;

    final fut = _resolvePlayInfo(key, src, id, ep: ep, epid: epid, forceProxy: forceProxy, forceDirect: forceDirect, forceClient: forceClient, preferRoute: preferRoute);
    _inFlight[key] = fut;
    fut.whenComplete(() {
      if (identical(_inFlight[key], fut)) _inFlight.remove(key);
    }).ignore();
    return fut;
  }

  Future<PlayInfo> _resolvePlayInfo(
    String key,
    String src,
    String id, {
    required int ep,
    String? epid,
    required bool forceProxy,
    required bool forceDirect,
    bool forceClient = false,
    String? preferRoute,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final prefer = (preferRoute ?? '').trim();
    // 0. 同源上次成功线路：直接走该线路解析，不跑 RouteRanker 测速；失败静默回退下方排序逻辑。
    if (prefer.isNotEmpty && !forceProxy && !forceDirect && !forceClient && src != 'av' && src != 'local' && prefer != 'local') {
      final hit = await _tryPreferredRoute(key, src, id, ep: ep, epid: epid, prefer: prefer, now: now);
      if (hit != null) return hit;
    }
    final ranked = RouteRanker.instance.rank(
      src: src,
      baseUrl: MediaHubApi.baseUrl,
      manualPreferred: forceProxy ? MediaLoadPath.proxy : (forceDirect ? MediaLoadPath.direct : (forceClient ? MediaLoadPath.client : null)),
    );
    // 1. 按当前网络（LAN vs Tailscale/IPv6 WAN）动态排序：端侧排在前面时先客户端直连解析；
    //    手动选择「客户端直连」时强制只走端侧解析，不支持就报错让调用方回退。
    if (forceClient && !ClientResolver.instance.supports(src)) {
      throw StateError('该源不支持客户端直连解析');
    }
    final tryClient = prefer == 'local'
        ? false
        : (forceClient || (!forceProxy && ranked.contains(MediaLoadPath.client) && ranked.indexOf(MediaLoadPath.client) <= ranked.indexOf(MediaLoadPath.direct)));
    if (tryClient) {
      await ClientResolver.instance.ensureLoaded(() async {
        final r = await MediaHubApi.instance._getJson('/v4/client-rules', timeout: const Duration(seconds: 6));
        return r is Map ? r.cast<String, dynamic>() : null;
      });
      final t0 = DateTime.now().millisecondsSinceEpoch;
      final direct = await ClientResolver.instance.tryResolvePlay(src, id, ep: ep);
      final cost = DateTime.now().millisecondsSinceEpoch - t0;
      if (direct != null) {
        RouteRanker.instance.noteOutcome(src, MediaLoadPath.client, ok: true, ms: cost);
        final info = PlayInfo(direct.url, direct.headers, 'client');
        _put(key, info, now, ttlMs: direct.ttlMs);
        return info;
      }
      RouteRanker.instance.noteOutcome(src, MediaLoadPath.client, ok: false, ms: cost);
      if (forceClient) {
        throw StateError('该源暂不支持客户端直连解析');
      }
    }
    // 2. 回退 NAS 后端解析：失败时按后端 reason 抛具体原因，不再静默糊成「线路解析失败」。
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
      final r = await http
          .get(Uri.parse('${MediaHubApi._base}/api/s/m3u8?$p'), headers: MediaHubApi.extraHeaders)
          .timeout(const Duration(seconds: 30));
      dynamic d;
      try {
        d = jsonDecode(utf8.decode(r.bodyBytes));
      } catch (_) {
        d = null;
      }
      if (d is Map) {
        final reason = '${d['reason'] ?? ''}'.trim();
        if (reason.isNotEmpty) {
          final notice = '${d['notice'] ?? ''}'.trim();
          throw PlayResolveException(
              reason, noticeForReason(reason, notice: notice, fallback: reasonNotice('upstream_error')));
        }
      }
      if (d is Map && d['url'] is String && '${d['url']}'.isNotEmpty) {
        var u = '${d['url']}';
        if (u.startsWith('/')) u = '${MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '')}$u';
        final hd = <String, String>{};
        if (d['headers'] is Map) {
          (d['headers'] as Map).forEach((k, v) => hd['$k'] = '$v');
        }
        final expAt = int.tryParse('${d['expires_at'] ?? d['expiresAt'] ?? ''}');
        final dynamicTtl = (expAt != null && expAt > now + 15000) ? (expAt - now - 15000) : _ttlMs;
        final route = '${d['route'] ?? 'proxy'}';
        if (route == 'local') hd.clear(); // 本地文件直链：不带源站/代理头
        final info = PlayInfo(u, hd, route);
        _put(key, info, now, ttlMs: dynamicTtl);
        return info;
      }
      // 旧后端/异常响应没有 reason 时保持原兜底（走代理 URL），避免破坏既有播放路径。
    } on PlayResolveException {
      rethrow;
    } on TimeoutException {
      throw PlayResolveException('timeout', reasonNotice('timeout'));
    } catch (e) {
      final s = '$e';
      if (s.contains('SocketException') || s.contains('Connection') || s.contains('ENETUNREACH') ||
          s.contains('Failed host lookup') || s.contains('Network is unreachable')) {
        throw PlayResolveException('network', reasonNotice('network'));
      }
    }
    final fb = PlayInfo(MediaHubApi.playUrl(src, id, ep: ep), const {}, src == 'av' || src == 'local' ? 'local' : 'proxy');
    // 失败结果只缓存 30s，避免长时间锁死
    _put(key, fb, now, ttlMs: 30 * 1000);
    return fb;
  }

  /// 尝试按上次成功线路解析；超时/异常/无可播返回 null（调用方回退原测速排序逻辑）。
  Future<PlayInfo?> _tryPreferredRoute(
    String key,
    String src,
    String id, {
    required int ep,
    String? epid,
    required String prefer,
    required int now,
  }) async {
    try {
      if (prefer == 'client') {
        if (!ClientResolver.instance.supports(src)) return null;
        await ClientResolver.instance.ensureLoaded(() async {
          final r = await MediaHubApi.instance._getJson('/v4/client-rules', timeout: const Duration(seconds: 6));
          return r is Map ? r.cast<String, dynamic>() : null;
        });
        final t0 = DateTime.now().millisecondsSinceEpoch;
        final direct = await ClientResolver.instance.tryResolvePlay(src, id, ep: ep).timeout(const Duration(seconds: 8));
        final cost = DateTime.now().millisecondsSinceEpoch - t0;
        if (direct == null) {
          RouteRanker.instance.noteOutcome(src, MediaLoadPath.client, ok: false, ms: cost);
          return null;
        }
        RouteRanker.instance.noteOutcome(src, MediaLoadPath.client, ok: true, ms: cost);
        final info = PlayInfo(direct.url, direct.headers, 'client');
        _put(key, info, now, ttlMs: direct.ttlMs);
        return info;
      }
      if (prefer != 'direct' && prefer != 'proxy') return null;
      final q = <String, String>{
        'src': src,
        'id': id,
        'ep': '$ep',
        'fmt': 'json',
        if (epid != null && epid.isNotEmpty) 'epid': epid,
        if (prefer == 'direct') 'force_direct': '1',
      };
      final p = q.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');
      final d = await MediaHubApi.instance._getJson('/api/s/m3u8?$p', timeout: const Duration(seconds: 10));
      if (d is! Map || d['url'] is! String || '${d['url']}'.isEmpty) return null;
      var u = '${d['url']}';
      if (u.startsWith('/')) u = '${MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '')}$u';
      final hd = <String, String>{};
      if (d['headers'] is Map) {
        (d['headers'] as Map).forEach((k, v) => hd['$k'] = '$v');
      }
      final expAt = int.tryParse('${d['expires_at'] ?? d['expiresAt'] ?? ''}');
      final dynamicTtl = (expAt != null && expAt > now + 15000) ? (expAt - now - 15000) : _ttlMs;
      final route = '${d['route'] ?? prefer}';
      if (route == 'local') hd.clear();
      final info = PlayInfo(u, hd, route);
      _put(key, info, now, ttlMs: dynamicTtl);
      return info;
    } catch (_) {
      return null;
    }
  }

  void _put(String key, PlayInfo info, int now, {int? ttlMs}) {
    final ttl = ttlMs ?? _ttlMs;
    _cache.remove(key);
    _cache[key] = (info: info, exp: now + ttl);
    while (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    // 落盘：TTL 取内存 TTL 与磁盘 TTL 的较小值（dy 短 TTL），写盘异常不影响播放。
    try {
      final src = key.split('|').first;
      final diskExp = now + (ttl < _diskTtlFor(src) ? ttl : _diskTtlFor(src));
      _disk.remove(key);
      _disk[key] = {
        'url': info.url,
        'headers': info.headers,
        'route': info.route,
        'exp': diskExp,
      };
      while (_disk.length > _maxEntries) {
        _disk.remove(_disk.keys.first);
      }
      _saving = _persist();
      unawaited(_saving);
    } catch (_) {
      // 写盘失败不影响播放
    }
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

  /// GET /api/ui/layout：列数/卡片字段开关（服务端下发）。失败由调用方静默。
  Future<Map<String, dynamic>> uiLayoutJson() async {
    final d = await MediaHubApi.instance._getJson('/api/ui/layout', timeout: const Duration(seconds: 8));
    return d is Map ? d.cast<String, dynamic>() : <String, dynamic>{};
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
    bool confirmed = false,
  }) async {
    final d = await postJson('/api/taste/set', {
      'src': src,
      'vid': vid,
      'verdict': verdict,
      'title': title,
      'cover': cover,
      'kind': kind,
      'url': url,
      'confirmed': confirmed,
    });
    // 「不喜欢」/取消喜欢后立刻让 /api/taste/bans 的 60s 缓存失效，避免返回列表仍被旧缓存过滤或继续显示。
    MediaHubApi.clearTasteBansCache();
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

  /// 本地 AV 库相似推荐（同演员优先，不足补同标签）；/api/s/related 不覆盖 av。
  Future<List<MediaItem>> avRelated(String id, {int limit = 12}) async {
    try {
      final d = await MediaHubApi.instance._getJson(
        '/api/av/related?id=${Uri.encodeQueryComponent(id)}',
        timeout: const Duration(seconds: 20),
      );
      final raw = d is Map && d['items'] is List ? d['items'] as List : const [];
      return raw
          .whereType<Map>()
          .map((e) => MediaItem.fromJson({...e.cast<String, dynamic>(), 'src': 'av'}))
          .where((e) => e.id.isNotEmpty)
          .take(limit)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<ListResult> sAuthor(String src, String name, {String aid = '', int page = 1}) async {
    final d = await MediaHubApi.instance._getJson(
      '/api/s/author?src=${Uri.encodeQueryComponent(src)}&name=${Uri.encodeQueryComponent(name)}'
      '${aid.isNotEmpty ? '&aid=${Uri.encodeQueryComponent(aid)}' : ''}&page=$page',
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

/// 观看记录接口：GET /api/history、POST /api/history、DELETE /api/history。
extension MediaHubHistoryApi on MediaHubApi {
  Future<Map<String, dynamic>> historyPage({int limit = 200, int offset = 0}) async {
    final d = await MediaHubApi.instance._getJson(
      '/api/history?limit=$limit&offset=$offset',
      timeout: const Duration(seconds: 15),
    );
    if (d is Map) return d.cast<String, dynamic>();
    if (d is List) return {'items': d, 'total': d.length};
    return {'items': const [], 'total': 0};
  }

  /// 记录观看：fire-and-forget，任何错误都静默忽略，不影响页面/播放。
  Future<void> historyAdd({
    required String src,
    required String id,
    required String title,
    String cover = '',
    int ep = 0,
    num progress = 0,
    num duration = 0,
    String kind = 'video',
  }) async {
    if (src.isEmpty || id.isEmpty) return;
    try {
      final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
      await http
          .post(
            Uri.parse('$base/api/history'),
            headers: {...MediaHubApi.extraHeaders, 'Content-Type': 'application/json'},
            body: jsonEncode({
              'src': src,
              'id': id,
              'title': title,
              'cover': cover,
              'ep': ep,
              'progress': progress,
              'duration': duration,
              'kind': kind,
            }),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  /// 清空全部观看记录。
  Future<void> historyClear() async {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final r = await http
        .delete(Uri.parse('$base/api/history?all=1'), headers: MediaHubApi.extraHeaders)
        .timeout(const Duration(seconds: 10));
    if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('HTTP ${r.statusCode}');
  }

  /// 删除单条观看记录。
  Future<void> historyDelete(String src, String id) async {
    final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final r = await http
        .delete(
          Uri.parse('$base/api/history?src=${Uri.encodeQueryComponent(src)}&id=${Uri.encodeQueryComponent(id)}'),
          headers: MediaHubApi.extraHeaders,
        )
        .timeout(const Duration(seconds: 10));
    if (r.statusCode < 200 || r.statusCode >= 300) throw Exception('HTTP ${r.statusCode}');
  }
}

extension MediaHubDownloadSubApi on MediaHubApi {
  Future<Map<String, dynamic>> sDownload({required String src, required String id, required String title, required List<Map<String, dynamic>> eps}) async {
    final r = await postJson('/api/s/download', {'src': src, 'id': id, 'title': title, 'eps': eps});
    return r is Map ? r.cast<String, dynamic>() : <String, dynamic>{};
  }

  /// 纯图集下载入队：eps 传空数组，后端按图集任务跑并返回 ok + job id。
  Future<Map<String, dynamic>> sDownloadGallery({required String src, required String id, required String title}) =>
      sDownload(src: src, id: id, title: title, eps: const []);

  /// 直链视频下载（草榴内嵌 mp4 等无插件下载能力的源）→ /api/s/dl_url。
  Future<Map<String, dynamic>> sDownloadUrl({required String url, String title = '', String name = ''}) async {
    final r = await postJson('/api/s/dl_url', {'url': url, 'title': title, 'name': name});
    return r is Map ? r.cast<String, dynamic>() : <String, dynamic>{};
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
