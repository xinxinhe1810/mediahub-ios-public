import 'package:shared_preferences/shared_preferences.dart';

/// 续播进度本地缓存（v4.2）：按 源/条目/逻辑分集 独立保存播放位置（秒），兼容读取旧无分集键。
class PlaybackResume {
  static const _prefix = 'mh_resume_';
  static final Map<String, int> _mem = {};
  static final Map<String, DateTime> _lastWrite = {};

  static String _legacyKey(String src, String id) => '$_prefix${src}_$id';
  static String _key(String src, String id, int ep) => '$_prefix${src}_${id}_ep${ep < 1 ? 1 : ep}';

  static Future<int> load(String src, String id, {int ep = 1}) async {
    final k = _key(src, id, ep);
    if (_mem.containsKey(k)) return _mem[k]!;
    try {
      final sp = await SharedPreferences.getInstance();
      int? v = sp.getInt(k);
      if (v == null && ep <= 1) {
        v = sp.getInt(_legacyKey(src, id));
      }
      final out = v ?? 0;
      _mem[k] = out;
      return out;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> save(String src, String id, Duration pos, {int ep = 1, bool force = false}) async {
    final sec = pos.inSeconds;
    if (sec < 3) return;
    final k = _key(src, id, ep);
    _mem[k] = sec;
    final now = DateTime.now();
    final last = _lastWrite[k];
    if (!force && last != null && now.difference(last).inSeconds < 2) return;
    _lastWrite[k] = now;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(k, sec);
    } catch (_) {}
  }

  static Future<void> clear(String src, String id, {int ep = 1}) async {
    final k = _key(src, id, ep);
    _mem.remove(k);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(k);
    } catch (_) {}
  }
}
