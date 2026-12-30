import 'package:shared_preferences/shared_preferences.dart';

/// 续播进度本地缓存：按 源/条目 保存最近播放位置（秒），最多保留最近使用项。
class PlaybackResume {
  static const _prefix = 'mh_resume_';
  static final Map<String, int> _mem = {};
  static final Map<String, DateTime> _lastWrite = {};

  static String _key(String src, String id) => '$_prefix${src}_$id';

  static Future<int> load(String src, String id) async {
    final k = _key(src, id);
    if (_mem.containsKey(k)) return _mem[k]!;
    try {
      final sp = await SharedPreferences.getInstance();
      final v = sp.getInt(k) ?? 0;
      _mem[k] = v;
      return v;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> save(String src, String id, Duration pos, {bool force = false}) async {
    final sec = pos.inSeconds;
    if (sec < 3) return;
    final k = _key(src, id);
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

  static Future<void> clear(String src, String id) async {
    final k = _key(src, id);
    _mem.remove(k);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(k);
    } catch (_) {}
  }
}
