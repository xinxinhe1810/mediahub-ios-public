import 'dart:typed_data';

/// 列表图片解码优化（v4.3）：降分辨率解码。
/// 按「布局宽度 × 屏幕 DPR」推算 cacheWidth（并封顶 maxPx / 下限 minPx），
/// 交给 Flutter 引擎在后台解码线程按目标尺寸直接解码，避免卡片墙按原图几百万像素解码
/// 把主线程/raster 卡住，同时减少内存峰值（OOM）。
class ImageDecode {
  static const int defaultMaxPx = 720;
  static const int defaultMinPx = 96;

  /// 估算解码宽度（像素）：logicalWidth * dpr，夹在 [minPx, maxPx]。
  static int targetCacheWidth({
    required double logicalWidth,
    double dpr = 2.0,
    int maxPx = defaultMaxPx,
    int minPx = defaultMinPx,
  }) {
    if (logicalWidth <= 0) return minPx;
    final scale = dpr <= 0 ? 1.0 : dpr;
    final px = (logicalWidth * scale).round();
    final hi = maxPx < minPx ? minPx : maxPx;
    return px.clamp(minPx, hi);
  }

  /// 列表卡片（全宽 / 两列 / 三列）常用宽度；留 2px 防边界误差。
  static int cacheWidthForCard(double logicalWidth, {double dpr = 2.0, int maxPx = defaultMaxPx}) =>
      targetCacheWidth(logicalWidth: logicalWidth - 2, dpr: dpr, maxPx: maxPx);

  /// 估算解码高度（给定宽高比时使用），保证同时约束宽高避免超长图超采样。
  static int targetCacheHeight({required double logicalWidth, required double aspectRatio, double dpr = 2.0, int maxPx = defaultMaxPx}) {
    if (aspectRatio <= 0) return defaultMinPx;
    return targetCacheWidth(logicalWidth: logicalWidth / aspectRatio, dpr: dpr, maxPx: maxPx);
  }

  /// 仅用于校验字节流非空（解码前粗筛，避免无效请求进入解码队列）。
  static bool looksDecodable(Uint8List? bytes) => bytes != null && bytes.length >= 12;
}
