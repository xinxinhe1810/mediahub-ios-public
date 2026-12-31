import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

import '../api/mediahub_api.dart';

/// App 内缓存清理（v4.3）：只清本机缓存，不动 NAS / 后端数据。
/// - 图片：Flutter ImageCache（内存）、App 临时目录下的图片/代理缓存；
/// - 视频：LocalHlsProxy 的 App Cache/hls 分片缓存、playInfo 内存 LRU。
class CacheCleaner {
  /// 测试可注入目录，避免依赖 path_provider 平台通道。
  static String? tempDirOverride;
  static String? appCacheDirOverride;

  static Future<Directory?> _dir(Future<Directory> Function() getter, String? override) async {
    if (override != null) {
      final d = Directory(override);
      return d;
    }
    try {
      return await getter();
    } catch (_) {
      return null;
    }
  }

  static Future<int> _sizeOf(FileSystemEntity e) async {
    try {
      if (e is File) return await e.length();
      if (e is Directory) {
        var sum = 0;
        await for (final c in e.list(recursive: true, followLinks: false)) {
          if (c is File) sum += await c.length();
        }
        return sum;
      }
    } catch (_) {}
    return 0;
  }

  static Future<int> _clearDir(Directory? d) async {
    if (d == null) return 0;
    var freed = 0;
    try {
      if (!await d.exists()) return 0;
      final children = await d.list(followLinks: false).toList();
      for (final c in children) {
        freed += await _sizeOf(c);
        try {
          await c.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
    return freed;
  }

  /// 清除图片缓存（内存 + App 临时目录 + 磁盘 LRU 图片缓存 cacheDir/mh_img）。返回释放字节数。
  static Future<int> clearImageCache() async {
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}
    var freed = 0;
    final tmp = await _dir(getTemporaryDirectory, tempDirOverride);
    freed += await _clearDir(tmp);
    final cache = await _dir(getApplicationCacheDirectory, appCacheDirOverride);
    if (cache != null) {
      freed += await _clearDir(Directory('${cache.path}/mh_img'));
    }
    return freed;
  }

  /// 当前 App 内缓存占用（图片磁盘缓存 + HLS 视频分片缓存），仅统计不清理。
  static Future<({int imageBytes, int videoBytes})> usage() async {
    var img = 0;
    var vid = 0;
    final cache = await _dir(getApplicationCacheDirectory, appCacheDirOverride);
    if (cache != null) {
      img += await _sizeOf(Directory('${cache.path}/mh_img'));
      vid += await _sizeOf(Directory('${cache.path}/hls'));
    }
    return (imageBytes: img, videoBytes: vid);
  }

  /// 清除视频缓存（HLS 代理分片磁盘缓存 + playInfo 内存 LRU）。返回释放字节数。
  static Future<int> clearVideoCache() async {
    MediaHubPlayInfoApi.clearCache();
    final cache = await _dir(getApplicationCacheDirectory, appCacheDirOverride);
    var freed = 0;
    if (cache != null) {
      freed += await _clearDir(Directory('${cache.path}/hls'));
      // 兼容：部分版本把分片放在 cache 根目录的 hls_* 子目录
      try {
        if (await cache.exists()) {
          await for (final c in cache.list(followLinks: false)) {
            if (c is Directory && c.path.contains('hls_')) {
              freed += await _sizeOf(c);
              try { await c.delete(recursive: true); } catch (_) {}
            }
          }
        }
      } catch (_) {}
    }
    return freed;
  }

  /// 一次性清理图片 + 视频缓存。
  static Future<int> clearAll() async {
    final a = await clearImageCache();
    final b = await clearVideoCache();
    return a + b;
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
