import 'package:shared_preferences/shared_preferences.dart';

/// 手动线路偏好：manual:'direct' | 'proxy'；以后优先按手动，未设置则走后端自动最优。
/// 带进程内内存缓存：播放路径可直接同步读取，避免每次 await SharedPreferences。
class RoutePrefs {
  static const _videoPrefix = 'mh_manual_video_';
  static const _imgPrefix = 'mh_manual_img_';

  static final Map<String, String?> _videoMem = {};
  static final Map<String, String?> _imgMem = {};

  static String? videoSync(String src) => src.isEmpty ? null : _videoMem[src];
  static String? imgSync(String src) => src.isEmpty ? null : _imgMem[src];

  static void clearMemoryCache() {
    _videoMem.clear();
    _imgMem.clear();
  }

  static Future<String?> manualVideo(String src) async {
    if (src.isEmpty) return null;
    if (_videoMem.containsKey(src)) return _videoMem[src];
    try {
      final sp = await SharedPreferences.getInstance();
      final v = sp.getString('$_videoPrefix$src');
      final r = (v == 'direct' || v == 'proxy' || v == 'client') ? v : null;
      _videoMem[src] = r;
      return r;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setManualVideo(String src, String? route) async {
    if (src.isEmpty) return;
    _videoMem[src] = (route == 'direct' || route == 'proxy' || route == 'client') ? route : null;
    try {
      final sp = await SharedPreferences.getInstance();
      if (route == null || route.isEmpty) {
        await sp.remove('$_videoPrefix$src');
      } else {
        await sp.setString('$_videoPrefix$src', route);
      }
    } catch (_) {}
  }

  static Future<String?> manualImg(String src) async {
    if (src.isEmpty) return null;
    if (_imgMem.containsKey(src)) return _imgMem[src];
    try {
      final sp = await SharedPreferences.getInstance();
      final v = sp.getString('$_imgPrefix$src');
      final r = (v == 'direct' || v == 'proxy') ? v : null;
      _imgMem[src] = r;
      return r;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setManualImg(String src, String? route) async {
    if (src.isEmpty) return;
    _imgMem[src] = (route == 'direct' || route == 'proxy') ? route : null;
    try {
      final sp = await SharedPreferences.getInstance();
      if (route == null || route.isEmpty) {
        await sp.remove('$_imgPrefix$src');
      } else {
        await sp.setString('$_imgPrefix$src', route);
      }
    } catch (_) {}
  }
}
