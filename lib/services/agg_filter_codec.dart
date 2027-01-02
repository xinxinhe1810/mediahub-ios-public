/// 全站聚合筛选项编码（v5.16）。
///
/// 后端当前 /api/agg/list 的 `f` 协议为 `src:tab[:cat]`，而 catalog 里有些源的
/// tab key 本身含冒号（如 `cpt` 的 `cat:cosplay`、`ht` 的 `duanju:new`）。
/// 直接 split(':') 会把 tab 拆坏，因此解析时优先用 catalog 里的真实 tab key
/// 做最长前缀匹配；网络层保持旧 `src:tab[:cat]` 字符串（对含冒号 tab 仍可被
/// 后端按 src:tab:cat 规则映射），后续后端若切换 JSON / `src\tTab\tcat`，
/// 只需改 [wire] 即可保持兼容。
class AggFilterEntry {
  final String src;
  final String tab;
  final String cat;

  const AggFilterEntry(this.src, this.tab, {this.cat = ''});

  bool get hasCat => cat.isNotEmpty;

  /// 本地持久化/比较用的规范 key（与历史 src:tab[:cat] 兼容）。
  String get key => hasCat ? '$src:$tab:$cat' : '$src:$tab';

  /// 发送给 /api/agg/list 的 f 参数。
  ///
  /// 当前后端（app.py `_agg_parse_filters`）只认冒号分隔；对含冒号的 tab key：
  /// - `cpt:cat:cosplay` 解析为 tab=cat, cat=cosplay，后端 `_plugin_cat_tab`
  ///   拼回 `cat:cosplay`，可正常工作；
  /// - `ht:duanju:new` 同理经 plugin 映射可用。
  /// 因此这里与 key 保持一致；后端改为 JSON/tab 分隔时改这里即可。
  String get wire => key;
}

class AggFilterCodec {
  static List<Map<String, dynamic>> _tabsOf(List<Map<String, dynamic>> catalog, String src) {
    for (final s in catalog) {
      if ('${s['src']}' != src) continue;
      final raw = s['tabs'];
      if (raw is! List) return const [];
      return raw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    }
    return const [];
  }

  /// catalog 中该源的全部 tab key。
  static List<String> tabKeys(List<Map<String, dynamic>> catalog, String src) {
    return [for (final t in _tabsOf(catalog, src)) '${t['key']}'].where((e) => e.isNotEmpty).toList();
  }

  /// 解析一条 f 字符串；优先按 catalog 里最长的 tab key 匹配，避免 tab 内冒号被拆坏。
  static AggFilterEntry parse(String raw, List<Map<String, dynamic>> catalog) {
    final s = raw.trim();
    final i = s.indexOf(':');
    if (i <= 0) return AggFilterEntry('', s);
    final src = s.substring(0, i);
    String? bestTab;
    var rest = '';
    for (final tk in tabKeys(catalog, src)) {
      final prefix = '$src:$tk';
      if (s == prefix) {
        if (bestTab == null || tk.length > bestTab.length) {
          bestTab = tk;
          rest = '';
        }
      } else if (s.startsWith('$prefix:')) {
        if (bestTab == null || tk.length > bestTab.length) {
          bestTab = tk;
          rest = s.substring(prefix.length + 1);
        }
      }
    }
    if (bestTab != null) return AggFilterEntry(src, bestTab, cat: rest);
    // catalog 尚未加载或未知条件：退回旧 split 语义（最多 3 段，cat 保留其余冒号）。
    final ps = s.split(':');
    if (ps.length < 2) return AggFilterEntry(src, '');
    return AggFilterEntry(src, ps[1], cat: ps.length > 2 ? ps.sublist(2).join(':') : '');
  }

  static String srcOf(String raw) {
    final i = raw.indexOf(':');
    return i > 0 ? raw.substring(0, i) : raw;
  }

  static bool isUnderTab(AggFilterEntry e, String src, String tab) => e.src == src && e.tab == tab;
}
