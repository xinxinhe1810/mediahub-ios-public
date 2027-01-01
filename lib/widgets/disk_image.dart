import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../services/disk_image_cache.dart';

/// 磁盘 LRU 优先的图片 Provider：先读 `DiskImageCache`（cacheDir/mh_img），miss 再下载并落盘；
/// 解码时按 cacheWidth 降分辨率。失败抛错交给 RouteImage.errorBuilder 走路由回退。
class DiskImage extends ImageProvider<DiskImage> {
  final String src;
  final String url;
  final int? cacheWidth;
  final ImageDecoderCallback? decoderOverride;
  /// 解码失败自动重试代数：参与缓存 key，>0 时绕过磁盘缓存重新下载。
  final int retry;

  const DiskImage({
    required this.src,
    required this.url,
    this.cacheWidth,
    this.decoderOverride,
    this.retry = 0,
  });

  @override
  Future<DiskImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<DiskImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(DiskImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
      debugLabel: key.url,
    );
  }

  Future<ui.Codec> _loadAsync(DiskImage key, ImageDecoderCallback decode) async {
    final bytes = await DiskImageCache.getOrFetch(key.src, key.url,
        w: key.cacheWidth, bypassCache: key.retry > 0);
    if (bytes == null || bytes.isEmpty) {
      throw StateError('DiskImage: failed to load ${key.url}');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    // 注意：不要手动 ImageDescriptor.encoded + dispose（在后台解码线程里会与 codec 生命周期竞态，
    // iOS 上表现为 EXC_BAD_ACCESS/SIGSEGV 闪退）。降分辨率交给 ResizeImage 走引擎标准路径。
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is DiskImage &&
      other.src == src &&
      other.url == url &&
      other.cacheWidth == cacheWidth &&
      other.retry == retry;

  @override
  int get hashCode => Object.hash(src, url, cacheWidth, retry);
}
