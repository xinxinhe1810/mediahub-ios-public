/// 安全受控的加密图床隐藏 WebView HTML 生成器（借鉴 Yui chigua_images.html）：
/// - 配置（scriptUrl / SRI integrity / allowedImgHosts / attr）由 /v4/client-rules 动态下发，换站无需重打 IPA；
/// - HTML 强制锁死 Content-Security-Policy (default-src 'none') + SRI 哈希校验，防止源站脚本被篡改；
/// - 限制单图 <= 12MB 且提供 expire 强制清理，防止内存泄漏。
class ImageDecoderRule {
  final String scriptUrl;
  final String integrity;
  final List<String> allowedImgHosts;
  final String loaderAttr;

  const ImageDecoderRule({
    required this.scriptUrl,
    required this.integrity,
    required this.allowedImgHosts,
    this.loaderAttr = 'z-image-loader-url',
  });

  static final _sriPattern = RegExp(r'^sha(256|384|512)-[A-Za-z0-9+/=]{32,}$');

  static ImageDecoderRule? fromJson(Map<String, dynamic> j) {
    final sUrl = '${j['scriptUrl'] ?? ''}'.trim();
    final sri = '${j['integrity'] ?? ''}'.trim();
    final uri = Uri.tryParse(sUrl);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
    if (!_sriPattern.hasMatch(sri)) return null;
    final hosts = <String>[];
    if (j['allowedImgHosts'] is List) {
      for (final h in (j['allowedImgHosts'] as List)) {
        final s = '$h'.trim().toLowerCase();
        if (s.isNotEmpty && !s.contains(' ') && !s.contains(';')) hosts.add(s);
      }
    }
    if (hosts.isEmpty) return null;
    final attr = '${j['loaderAttr'] ?? 'z-image-loader-url'}'.trim();
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(attr)) return null;
    return ImageDecoderRule(scriptUrl: sUrl, integrity: sri, allowedImgHosts: hosts, loaderAttr: attr);
  }
}

class SecureWebViewImageDecoder {
  static String buildLockedHtml(ImageDecoderRule rule) {
    final imgOrigins = rule.allowedImgHosts.map((h) => 'https://$h').join(' ');
    final csp = "default-src 'none'; "
        "script-src 'nonce-local' ${rule.scriptUrl}; "
        "worker-src blob:; "
        "img-src blob: data: $imgOrigins; "
        "connect-src blob: $imgOrigins; "
        "style-src 'unsafe-inline'; "
        "base-uri 'none'; form-action 'none'";
    return '''<!doctype html>
<html><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="$csp">
<style>body{margin:0}img{position:fixed;inset:0;width:4px;height:4px}</style>
</head><body>
<script src="${rule.scriptUrl}" integrity="${rule.integrity}" crossorigin="anonymous"></script>
<script nonce="local">
const tasks = new Map();
function renderImage(id, url) {
  const image = document.createElement('img');
  const task = { image, result: null };
  tasks.set(id, task);
  image.addEventListener('load', async () => {
    if (!image.src.startsWith('blob:') && !image.src.startsWith('data:image/')) return;
    try {
      const file = await (await fetch(image.src)).blob();
      if (!file.size || file.size > 12 * 1024 * 1024) throw Error('size');
      const reader = new FileReader();
      reader.onload = () => { task.result = String(reader.result || '').split(',')[1] || ''; };
      reader.onerror = () => { task.result = ''; };
      reader.readAsDataURL(file);
    } catch (_) { task.result = ''; }
  });
  image.setAttribute('${rule.loaderAttr}', url);
  document.body.appendChild(image);
}
function takeImage(id, expire) {
  const task = tasks.get(id);
  if (!task) return '';
  if (task.result === null && !expire) return null;
  task.image.remove();
  tasks.delete(id);
  return task.result || '';
}
</script></body></html>''';
  }
}
