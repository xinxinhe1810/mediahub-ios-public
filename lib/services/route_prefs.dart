import 'package:shared_preferences/shared_preferences.dart';

/// 手动线路偏好：manual:'direct' | 'proxy'；以后优先按手动，未设置则走后端自动最优。
class RoutePrefs {
  static const _videoPrefix = 'mh_manual_video_';
  static const _imgPrefix = 'mh_manual_img_';

  static Future<String?> manualVideo(String src) async {
    if (src.isEmpty) return null;
    try {
      final sp = await SharedPreferences.getInstance();
      final v = sp.getString('$_videoPrefix$src');
      return (v == 'direct' || v == 'proxy') ? v : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setManualVideo(String src, String? route) async {
    if (src.isEmpty) return;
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
    try {
      final sp = await SharedPreferences.getInstance();
      final v = sp.getString('$_imgPrefix$src');
      return (v == 'direct' || v == 'proxy') ? v : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setManualImg(String src, String? route) async {
    if (src.isEmpty) return;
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
