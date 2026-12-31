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

  const DiskImage({required this.src, required this.url, this.cacheWidth, this.decoderOverride});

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
    final bytes = await DiskImageCache.getOrFetch(key.src, key.url, w: key.cacheWidth);
    if (bytes == null || bytes.isEmpty) {
      throw StateError('DiskImage: failed to load ${key.url}');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final w = key.cacheWidth;
    if (w != null && w > 0) {
      final desc = await ui.ImageDescriptor.encoded(buffer);
      final codec = await desc.instantiateCodec(targetWidth: w);
      desc.dispose();
      return codec;
    }
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is DiskImage && other.src == src && other.url == url && other.cacheWidth == cacheWidth;

  @override
  int get hashCode => Object.hash(src, url, cacheWidth);
}
