import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api/mediahub_api.dart';
import '../models/local_dir.dart';

/// 列表页二级分类（v4.3）：来自后端导航配置 cats 或源站分类接口（AV 演员/片商/风格、糖心 标签/演员）。
class SourceCat {
  final String name;
  final int? count;

  /// 直接作为 /api/s/list 的 kind 使用的值（AV：cls/xxx、actor/xxx、tag/xxx）。
  final String? listKind;

  const SourceCat(this.name, {this.count, this.listKind});
}

class SourceCats {
  /// 解析 nav.json 的 cats 覆盖：cfg[src/kind] || cfg[src] → {order, hidden}。
  static List<String> parseNavCats(Map<String, dynamic> config, String src, String kind) {
    final cats = config['cats'];
    if (cats is! Map) return const [];
    final cfg = cats['$src/$kind'] ?? cats[src];
    if (cfg is! Map) return const [];
    final order = (cfg['order'] is List ? cfg['order'] as List : const [])
        .map((e) => '$e')
        .where((e) => e.trim().isNotEmpty)
        .toList();
    final hidden = (cfg['hidden'] is List ? cfg['hidden'] as List : const []).map((e) => '$e').toSet();
    return order.where((e) => !hidden.contains(e)).toList();
  }

  static Set<String> parseNavHidden(Map<String, dynamic> config, String src, String kind) {
    final cats = config['cats'];
    if (cats is! Map) return const {};
    final cfg = cats['$src/$kind'] ?? cats[src];
    if (cfg is! Map) return const {};
    return (cfg['hidden'] is List ? cfg['hidden'] as List : const []).map((e) => '$e').toSet();
  }

  static List<SourceCat> _rows(dynamic raw, {String? listKindPrefix}) {
    if (raw is! List) return const [];
    final out = <SourceCat>[];
    for (final e in raw) {
      if (e is String) {
        if (e.trim().isNotEmpty) out.add(SourceCat(e.trim()));
        continue;
      }
      if (e is! Map) continue;
      final name = '${e['name'] ?? e['title'] ?? e['label'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final count = int.tryParse('${e['count'] ?? e['n'] ?? ''}');
      final kind = '${e['kind'] ?? ''}'.trim();
      out.add(SourceCat(
        name,
        count: count,
        listKind: kind.isNotEmpty ? kind : (listKindPrefix != null ? '$listKindPrefix/$name' : null),
      ));
    }
    return out;
  }

  static Future<Map<String, dynamic>?> _get(String path) async {
    try {
      final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');
      final r = await http
          .get(Uri.parse('$base$path'), headers: {...MediaHubApi.extraHeaders})
          .timeout(const Duration(seconds: 8));
      if (r.statusCode < 200 || r.statusCode >= 300) return null;
      final d = jsonDecode(r.body);
      return d is Map ? d.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// 拉取 /api/nav/config，返回该源/kind 的 cats 顺序与隐藏集合（本地源也复用同一规则）。
  static Future<({List<String> order, Set<String> hidden})> navCats(String src, String kind) async {
    final navCfg = await _get('/api/nav/config');
    final navMap = navCfg == null
        ? const <String, dynamic>{}
        : (navCfg['config'] is Map ? (navCfg['config'] as Map).cast<String, dynamic>() : const <String, dynamic>{});
    return (
      order: parseNavCats(navMap, src, kind),
      hidden: parseNavHidden(navMap, src, kind),
    );
  }

  /// 本地短片目录按 nav 配置 cats 顺序/隐藏（按 cat 或去掉 av/ 前缀或 name 匹配）。
  static List<LocalDir> applyNavDirs(List<LocalDir> dirs, List<String> order, Set<String> hidden) {
    if (dirs.isEmpty || (order.isEmpty && hidden.isEmpty)) return dirs;
    List<String> keysOf(LocalDir d) => [
          d.cat,
          d.cat.replaceFirst('av/', ''),
          d.name,
        ].where((e) => e.trim().isNotEmpty).toList();
    bool isHidden(LocalDir d) => keysOf(d).any(hidden.contains);
    int rank(LocalDir d) {
      final keys = keysOf(d);
      for (var i = 0; i < order.length; i++) {
        if (keys.contains(order[i])) return i;
      }
      return 999;
    }

    final kept = dirs.where((d) => !isHidden(d)).toList();
    final indexed = kept.asMap().entries.toList();
    indexed.sort((a, b) {
      final r = rank(a.value).compareTo(rank(b.value));
      return r != 0 ? r : a.key.compareTo(b.key);
    });
    return [for (final e in indexed) e.value];
  }

  /// 拉取当前源/当前 tab 的二级分类；无则返回空（保持默认列表行为）。
  static Future<List<SourceCat>> fetch(String src, String kind) async {
    if (src.isEmpty) return const [];
    // 1) 后端导航配置里的 cats 覆盖（顺序 + 隐藏）
    final navCfg = await navCats(src, kind);
    final navOrder = navCfg.order;
    final navHidden = navCfg.hidden;

    List<SourceCat> rows = const [];
    if (src == 'tx') {
      final d = await _get('/api/tx/tags');
      if (d != null) {
        if (kind == 'actor') {
          rows = _rows(d['actors'], listKindPrefix: 'a');
        } else if (kind == 'tag') {
          rows = _rows(d['tags'], listKindPrefix: 'tag');
        }
      }
    } else if (src == 'av') {
      if (kind == 'actor') {
        final d = await _get('/api/av/actors');
        rows = _rows(d?['actors']);
      } else if (kind == 'studio') {
        final d = await _get('/api/av/studios');
        rows = _rows(d?['studios']);
      } else if (kind == 'tag') {
        final cls = await _get('/api/av/classes');
        final tags = await _get('/api/av/tags');
        rows = [..._rows(cls?['classes']), ..._rows(tags?['tags'], listKindPrefix: 'tag')];
      } else if (kind == 'all' || kind == 'rec' || kind == 'inc') {
        final cls = await _get('/api/av/classes');
        rows = _rows(cls?['classes']);
      }
    }

    // 2) 只有导航配置时：按配置顺序/隐藏生成
    if (rows.isEmpty && navOrder.isNotEmpty) {
      rows = [for (final n in navOrder) SourceCat(n)];
    } else if (rows.isNotEmpty && (navOrder.isNotEmpty || navHidden.isNotEmpty)) {
      final rank = {for (var i = 0; i < navOrder.length; i++) navOrder[i]: i};
      rows = rows.where((c) => !navHidden.contains(c.name)).toList()
        ..sort((a, b) => (rank[a.name] ?? 999).compareTo(rank[b.name] ?? 999));
    }
    return rows;
  }
}
