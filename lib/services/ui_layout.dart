import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/mediahub_api.dart';

/// 服务端下发的界面布局配置（GET /api/ui/layout）：
/// - columns.video / gallery / post：列表列数（1 或 2）；
/// - card.showScore / showAuthor / showDuration：卡片可选字段显隐。
/// 启动/进入页面时拉取，SharedPreferences 缓存优先生效，内置同值默认兜底，失败静默。
class UiLayout {
  final int videoColumns;
  final int galleryColumns;
  final int postColumns;
  final bool showScore;
  final bool showAuthor;
  final bool showDuration;
  final int version;

  /// 列表级布局覆盖：src -> {tab: mode}。
  /// mode: text(单列纯文字) / single(单列图文) / grid16x9 / grid3x4。
  /// 未配置的源/分类返回空串，调用方保持原有布局。
  final Map<String, Map<String, String>> lists;

  const UiLayout({
    this.videoColumns = 2,
    this.galleryColumns = 2,
    this.postColumns = 2,
    this.showScore = true,
    this.showAuthor = true,
    this.showDuration = true,
    this.version = 1,
    this.lists = const {'caoliu': {'20': 'text'}},
  });

  /// 内置默认：与后端默认返回同值。
  static const UiLayout defaults = UiLayout();

  static const String prefKey = 'mh_ui_layout_v1';

  /// 进入页面触发刷新的节流间隔，避免每次切页都请求。
  static const int refreshIntervalMs = 5 * 60 * 1000;

  static final ValueNotifier<UiLayout> notifier = ValueNotifier<UiLayout>(defaults);

  static UiLayout get current => notifier.value;

  static bool _loaded = false;
  static int _lastFetchMs = 0;
  static Future<void>? _inflight;

  static int _col(Object? raw, int fallback) {
    final v = int.tryParse('${raw ?? ''}') ?? fallback;
    return v <= 1 ? 1 : 2;
  }

  static bool _bool(Object? raw, bool fallback) {
    if (raw == null) return fallback;
    if (raw is bool) return raw;
    final s = '$raw'.trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes' || s == 'on') return true;
    if (s == 'false' || s == '0' || s == 'no' || s == 'off') return false;
    return fallback;
  }

  factory UiLayout.fromJson(Map<String, dynamic> j) {
    final cols = j['columns'] is Map ? j['columns'] as Map : const {};
    final card = j['card'] is Map ? j['card'] as Map : const {};
    final lists = <String, Map<String, String>>{};
    final rawLists = j['lists'];
    if (rawLists is Map) {
      rawLists.forEach((k, v) {
        if (v is Map) {
          final m = <String, String>{};
          v.forEach((tk, tv) {
            final mode = normalizeListMode('$tv');
            if (mode.isNotEmpty) m['$tk'] = mode;
          });
          if (m.isNotEmpty) lists['$k'] = m;
        }
      });
    }
    return UiLayout(
      videoColumns: _col(cols['video'], defaults.videoColumns),
      galleryColumns: _col(cols['gallery'], defaults.galleryColumns),
      postColumns: _col(cols['post'], defaults.postColumns),
      showScore: _bool(card['showScore'], defaults.showScore),
      showAuthor: _bool(card['showAuthor'], defaults.showAuthor),
      showDuration: _bool(card['showDuration'], defaults.showDuration),
      version: int.tryParse('${j['version'] ?? ''}') ?? defaults.version,
      lists: rawLists is Map ? lists : defaults.lists,
    );
  }

  Map<String, dynamic> toJson() => {
        'columns': {
          'video': videoColumns,
          'gallery': galleryColumns,
          'post': postColumns,
        },
        'card': {
          'showScore': showScore,
          'showAuthor': showAuthor,
          'showDuration': showDuration,
        },
        'lists': lists,
        'version': version,
      };

  static String normalizeListMode(String raw) {
    final v = raw.trim().toLowerCase();
    switch (v) {
      case 'text':
      case 'text1':
      case 'text_1':
      case 'single_text':
      case 'single-line-text':
        return 'text';
      case 'single':
      case 'single_image':
      case 'single_image_text':
      case 'list':
      case 'single-column':
        return 'single';
      case 'grid16x9':
      case 'grid_16_9':
      case 'grid2_16_9':
      case '2col_16x9':
      case '16x9':
      case '16:9':
        return 'grid16x9';
      case 'grid3x4':
      case 'grid_3_4':
      case 'grid2_3_4':
      case '2col_3x4':
      case '3x4':
      case '3:4':
        return 'grid3x4';
      default:
        return '';
    }
  }

  /// 取某源某 tab 的服务端下发布局；tab 可用 '*' 通配；没有返回 ''。
  String layoutFor(String src, String tab) {
    final m = lists[src];
    if (m == null) return '';
    return m[tab] ?? m['*'] ?? '';
  }

  /// 启动时读缓存（优先使用缓存值；无缓存保持内置默认）。
  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(prefKey);
      if (raw != null && raw.isNotEmpty) {
        final d = jsonDecode(raw);
        if (d is Map) notifier.value = UiLayout.fromJson(d.cast<String, dynamic>());
      }
    } catch (_) {
      // 缓存损坏/读取失败静默回退默认值
    }
  }

  /// 从服务端拉取并写缓存；失败静默保留当前值。
  static Future<void> refresh({bool force = false}) async {
    await load();
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && _lastFetchMs != 0 && now - _lastFetchMs < refreshIntervalMs) return;
    final pending = _inflight;
    if (pending != null) return pending;
    final fut = _fetchAndStore();
    _inflight = fut;
    try {
      await fut;
    } catch (_) {
    } finally {
      _inflight = null;
    }
  }

  static Future<void> _fetchAndStore() async {
    _lastFetchMs = DateTime.now().millisecondsSinceEpoch;
    try {
      final d = await MediaHubApi.instance.uiLayoutJson();
      if (d.isEmpty) return;
      final parsed = UiLayout.fromJson(d);
      notifier.value = parsed;
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString(prefKey, jsonEncode(parsed.toJson()));
      } catch (_) {}
    } catch (_) {
      // 拉取失败静默：继续使用缓存/默认
    }
  }

  /// 进入页面时调用：节流刷新，不阻塞 UI。
  static Future<void> ensureFresh() => refresh();

  /// 测试用：恢复默认并清内存状态。
  static void resetForTest() {
    notifier.value = defaults;
    _loaded = false;
    _lastFetchMs = 0;
    _inflight = null;
  }
}
