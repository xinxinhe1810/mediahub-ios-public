import 'dart:convert';
import 'dart:typed_data';

/// WebView 图片兜底脚本：页面加载完后从 DOM/Canvas 取图（支持 data:image 和同源 canvas）。
class WebViewImageResolver {
  static const extractScript = r'''
(() => {
  try {
    const im = document.querySelector('img');
    if (!im) return JSON.stringify({ type: 'none' });
    const src = im.currentSrc || im.src || '';
    if (src.startsWith('data:image/')) return JSON.stringify({ type: 'data', data: src });
    try {
      const w = im.naturalWidth || im.width || 0;
      const h = im.naturalHeight || im.height || 0;
      if (w > 0 && h > 0) {
        const c = document.createElement('canvas');
        c.width = w; c.height = h;
        c.getContext('2d').drawImage(im, 0, 0, w, h);
        const d = c.toDataURL('image/png');
        if (d && d.startsWith('data:image/')) return JSON.stringify({ type: 'data', data: d });
      }
    } catch (e) {}
    if (src.startsWith('http')) return JSON.stringify({ type: 'url', data: src });
    return JSON.stringify({ type: 'none' });
  } catch (e) {
    return JSON.stringify({ type: 'error', msg: String(e) });
  }
})()
''';

  static Uint8List? decodeResult(dynamic raw) {
    try {
      var s = '$raw'.trim();
      if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
        s = jsonDecode(s) as String;
      }
      final m = jsonDecode(s);
      if (m is! Map) return null;
      if (m['type'] != 'data') return null;
      final data = '${m['data'] ?? ''}';
      final comma = data.indexOf(',');
      if (comma < 0) return null;
      return base64Decode(data.substring(comma + 1));
    } catch (_) {
      return null;
    }
  }
}
