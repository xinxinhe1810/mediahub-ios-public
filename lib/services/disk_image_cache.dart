import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// 客户端磁盘 LRU 图片缓存（v4.3）：
/// - 目录：<App Cache>/mh_img（测试可 dirOverride）；
/// - key：src + url + w 的 64 位 FNV-1a 哈希；
/// - 上限默认 300MB（configure 可调），超限按最近访问时间淘汰最旧文件；
/// - 只读写本机磁盘，不触后端；清理由设置页「清除图片/视频缓存」/ CacheCleaner 调用。
class DiskImageCache {
  static const int defaultMaxBytes = 300 * 1024 * 1024;
  static int maxBytes = defaultMaxBytes;

  /// 测试可注入目录；为空时用 App Cache/mh_img。
  static String? dirOverride;
  /// 测试可注入 HTTP client 工厂（生产为空，走默认 http.Client）。
  static http.Client Function()? clientFactory;
  /// 测试开关：跳过真实磁盘读写（widget 测试里 FakeAsync 下文件 IO 会挂住）。
  static bool skipDisk = false;

  static void configureMaxBytes(int bytes) {
    if (bytes > 0) maxBytes = bytes;
  }

  static String keyOf(String src, String url, int? w) {
    final s = '$src|$url|${w ?? 0}';
    var h = 0xcbf29ce484222325;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(16, '0');
  }

  /// 图片魔数校验（JPEG/PNG/GIF/WEBP）：拦截错误页/文本/HTML 被当图片缓存。
  static bool isValidImageBytes(Uint8List b) {
    if (b.length < 3) return false;
    // JPEG FF D8 FF
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
    // PNG 89 50 4E 47
    if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return true;
    // GIF 47 49 46
    if (b.length >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) return true;
    // WEBP: RIFF....WEBP
    if (b.length >= 12 &&
        b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
        b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
      return true;
    }
    return false;
  }

  static Future<Directory?> _dir({bool create = false}) async {
    if (skipDisk) return null;
    try {
      String base;
      if (dirOverride != null) {
        base = dirOverride!;
      } else {
        final d = await getApplicationCacheDirectory();
        base = '${d.path}/mh_img';
      }
      final dir = Directory(base);
      if (create && !await dir.exists()) await dir.create(recursive: true);
      return dir;
    } catch (_) {
      return null;
    }
  }

  static Future<File?> _file(String src, String url, int? w, {bool createDir = false}) async {
    final dir = await _dir(create: createDir);
    if (dir == null) return null;
    return File('${dir.path}/${keyOf(src, url, w)}.img');
  }

  static Future<Uint8List?> get(String src, String url, {int? w}) async {
    try {
      final f = await _file(src, url, w);
      if (f == null || !await f.exists()) return null;
      final bytes = await f.readAsBytes();
      if (bytes.isEmpty || !isValidImageBytes(bytes)) {
        // 非法缓存（错误页/半截文件）直接删掉当 miss，触发重新下载
        try { await f.delete(); } catch (_) {}
        return null;
      }
      // 触达 LRU：刷新修改时间
      try {
        await f.setLastModified(DateTime.now());
      } catch (_) {}
      return bytes;
    } catch (_) {
      return null;
    }
  }

  static Future<void> put(String src, String url, Uint8List bytes, {int? w}) async {
    if (bytes.isEmpty || !isValidImageBytes(bytes)) return;
    try {
      final f = await _file(src, url, w, createDir: true);
      if (f == null) return;
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: false);
      await tmp.rename(f.path);
      await trim();
    } catch (_) {}
  }

  /// 删除某 (src,url,w) 的缓存文件（解码失败/缓存自愈用）。
  static Future<bool> delete(String src, String url, {int? w}) async {
    try {
      final f = await _file(src, url, w);
      if (f == null || !await f.exists()) return false;
      await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 优先磁盘，miss 时下载并落盘（单个请求超时 10s，失败返回 null 交给上层回退代理路由）。
  /// [bypassCache] 为 true 时跳过磁盘读取（解码失败自动重试一次用）。
  static Future<Uint8List?> getOrFetch(
    String src,
    String url, {
    int? w,
    http.Client? client,
    Duration timeout = const Duration(seconds: 10),
    bool bypassCache = false,
  }) async {
    final hit = bypassCache ? null : await get(src, url, w: w);
    if (hit != null) return hit;
    final own = client == null;
    final c = client ?? (clientFactory != null ? clientFactory!() : http.Client());
    try {
      final resp = await c.get(Uri.parse(url)).timeout(timeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300 && resp.bodyBytes.isNotEmpty) {
        if (!isValidImageBytes(resp.bodyBytes)) return null;
        await put(src, url, resp.bodyBytes, w: w);
        return resp.bodyBytes;
      }
    } catch (_) {
    } finally {
      if (own) {
        try { c.close(); } catch (_) {}
      }
    }
    return null;
  }

  /// 超限时按最近访问时间淘汰最旧文件（LRU）。
  static Future<int> trim() async {
    final dir = await _dir();
    if (dir == null || !await dir.exists()) return 0;
    try {
      final files = <MapEntry<File, FileStat>>[];
      var total = 0;
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File || !e.path.endsWith('.img')) continue;
        final st = await e.stat();
        total += st.size;
        files.add(MapEntry(e, st));
      }
      if (total <= maxBytes) return 0;
      files.sort((a, b) => a.value.modified.compareTo(b.value.modified));
      var removed = 0;
      for (final e in files) {
        if (total <= maxBytes) break;
        try {
          await e.key.delete();
          total -= e.value.size;
          removed += e.value.size;
        } catch (_) {}
      }
      return removed;
    } catch (_) {
      return 0;
    }
  }

  static Future<({int count, int bytes})> stats() async {
    final dir = await _dir();
    if (dir == null || !await dir.exists()) return (count: 0, bytes: 0);
    var count = 0;
    var bytes = 0;
    try {
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File || !e.path.endsWith('.img')) continue;
        count++;
        try {
          bytes += await e.length();
        } catch (_) {}
      }
    } catch (_) {}
    return (count: count, bytes: bytes);
  }

  static Future<int> clear() async {
    final dir = await _dir();
    if (dir == null || !await dir.exists()) return 0;
    var freed = 0;
    try {
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        try {
          freed += await e.length();
          await e.delete();
        } catch (_) {}
      }
    } catch (_) {}
    return freed;
  }

  static void resetForTest() {
    dirOverride = null;
    clientFactory = null;
    skipDisk = false;
    maxBytes = defaultMaxBytes;
  }
}
