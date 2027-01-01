import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 播放器偏好持久化（v4.3）：
/// 倍速、解码内核（自动/硬解 AVPlayer/软解 libmpv）、字幕样式（字号/描边/背景）、
/// 音量、播完自动连播、全局静音（v5.13）。全部走 SharedPreferences，App 内有效、不触后端。
class PlaybackSettings {
  static const _kSpeed = 'mh_player_speed';
  static const _kDecode = 'mh_player_decode';
  static const _kSubSize = 'mh_player_sub_size';
  static const _kSubStroke = 'mh_player_sub_stroke';
  static const _kSubBg = 'mh_player_sub_bg';
  static const _kAutoNext = 'mh_player_auto_next';
  static const _kVolume = 'mh_player_volume';
  static const _kMuted = 'mh_player_muted';

  /// 可选的倍速档位（补齐 1.75 档，覆盖常见短剧/教程场景）。
  static const List<double> speedOptions = [1.0, 1.25, 1.5, 1.75, 2.0];

  /// 解码内核偏好：auto 按容器智能路由；hw 强制 AVPlayer；sw 强制 libmpv。
  static const List<String> decodeOptions = ['auto', 'hw', 'sw'];

  /// 字幕字号档位：0 小 / 1 中 / 2 大。
  static const List<double> subFontSizes = [13.0, 15.0, 19.0];
  static const List<String> subSizeLabels = ['小', '中', '大'];

  static double speed = 1.0;
  static String decode = 'auto';
  static int subSize = 1;
  static bool subStroke = true;
  static bool subBg = true;
  static bool autoNext = true;
  static double volume = 1.0;
  /// 全局静音开关（v5.13）：首次安装默认静音；FeedView / PlayerPage 共用并实时同步。
  static bool muted = true;

  /// 可监听的全局静音状态：任一处切换后，正在播放/预加载的控制器同步更新 UI 与声音。
  static final ValueNotifier<bool> mutedNotifier = ValueNotifier<bool>(true);

  static bool _loaded = false;
  static bool get loaded => _loaded;

  static Future<void> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final sp0 = sp.getDouble(_kSpeed);
      speed = (sp0 != null && sp0 >= 0.5 && sp0 <= 3.0) ? sp0 : 1.0;
      final d = sp.getString(_kDecode);
      decode = (d != null && decodeOptions.contains(d)) ? d : 'auto';
      subSize = (sp.getInt(_kSubSize) ?? 1).clamp(0, 2);
      subStroke = sp.getBool(_kSubStroke) ?? true;
      subBg = sp.getBool(_kSubBg) ?? true;
      autoNext = sp.getBool(_kAutoNext) ?? true;
      final v = sp.getDouble(_kVolume);
      volume = (v != null && v >= 0 && v <= 1) ? v : 1.0;
      muted = sp.getBool(_kMuted) ?? true;
    } catch (_) {
      // 读取失败保持默认，不影响播放
    }
    mutedNotifier.value = muted;
    _loaded = true;
  }

  static Future<void> ensureLoaded() async {
    if (!_loaded) await load();
  }

  static double get subtitleFontSize => subFontSizes[subSize.clamp(0, 2)];

  static String decodeLabel(String pref) {
    switch (pref) {
      case 'hw':
        return '硬解';
      case 'sw':
        return '软解';
      default:
        return '自动';
    }
  }

  static Future<void> setSpeed(double v) async {
    speed = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble(_kSpeed, v);
    } catch (_) {}
  }

  static Future<void> setDecode(String v) async {
    if (!decodeOptions.contains(v)) return;
    decode = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kDecode, v);
    } catch (_) {}
  }

  static Future<void> setSubSize(int v) async {
    subSize = v.clamp(0, 2);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_kSubSize, subSize);
    } catch (_) {}
  }

  static Future<void> setSubStroke(bool v) async {
    subStroke = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kSubStroke, v);
    } catch (_) {}
  }

  static Future<void> setSubBg(bool v) async {
    subBg = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kSubBg, v);
    } catch (_) {}
  }

  static Future<void> setAutoNext(bool v) async {
    autoNext = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kAutoNext, v);
    } catch (_) {}
  }

  static Future<void> setVolume(double v) async {
    volume = v.clamp(0.0, 1.0);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble(_kVolume, volume);
    } catch (_) {}
  }

  /// 全局静音（v5.13）：写入持久化并通知所有监听方（FeedView / PlayerPage）。
  static Future<void> setMuted(bool v) async {
    muted = v;
    mutedNotifier.value = v;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kMuted, v);
    } catch (_) {}
  }

  /// 仅用于测试复位。
  static void resetForTest() {
    speed = 1.0;
    decode = 'auto';
    subSize = 1;
    subStroke = true;
    subBg = true;
    autoNext = true;
    volume = 1.0;
    muted = true;
    mutedNotifier.value = true;
    _loaded = false;
  }
}
