import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/player/webview_image_resolver.dart';

void main() {
  test('本地图片端点直接判定为本地路由', () {
    expect(MediaHubApi.localImageRoute('/api/av/img?p=%2Fx.jpg'), 'local');
    expect(MediaHubApi.localImageRoute('/files/a.jpg'), 'local');
    expect(MediaHubApi.localImageRoute('/api/ls/poster?id=1'), 'local');
    expect(MediaHubApi.localImageRoute('/api/gal/img?g=1&i=0'), 'local');
  });

  test('网络图片端点需要按源查询路由', () {
    expect(MediaHubApi.localImageRoute('/api/plugins/img?src=hv&url=https%3A%2F%2Fa.jpg'), '');
    expect(MediaHubApi.localImageRoute('/api/s/img?u=https%3A%2F%2Fa.jpg'), '');
  });

  test('WebView 兜底 data:image 结果可解码', () {
    final raw = '{"type":"data","data":"data:image/png;base64,AQIDBA=="}';
    final b = WebViewImageResolver.decodeResult(raw);
    expect(b, [1, 2, 3, 4]);
    expect(WebViewImageResolver.decodeResult('{"type":"none"}'), isNull);
  });
}
