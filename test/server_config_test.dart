import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/state/server_config.dart';

void main() {
  test('规范化服务端地址：补协议、去尾斜杠', () {
    expect(ServerConfig.normalizeBase('127.0.0.1:8890/'), 'http://127.0.0.1:8890');
    expect(ServerConfig.normalizeBase(' https://a.example.com/api/ '), 'https://a.example.com/api');
  });

  test('HGhub 风格 JSON：baseUrl + token', () async {
    final p = await ServerConfig.importFrom('{"name":"家里","baseUrl":"http://127.0.0.1:8890/","token":"abc"}');
    expect(p.name, '家里');
    expect(p.baseUrl, 'http://127.0.0.1:8890');
    expect(p.headers['Authorization'], 'Bearer abc');
  });

  test('兼容 server/api/url 字段', () async {
    final p = await ServerConfig.importFrom('{"server":"https://mh.example.com","headers":{"X-Test":"1"}}');
    expect(p.baseUrl, 'https://mh.example.com');
    expect(p.headers['X-Test'], '1');
  });

  test('AV 字幕时间轴匹配', () {
    const cues = [SubtitleCue(1.0, 3.0, '你好'), SubtitleCue(3.5, 5.0, '再见')];
    expect(subtitleTextAt(cues, 0.5), isNull);
    expect(subtitleTextAt(cues, 2.0), '你好');
    expect(subtitleTextAt(cues, 3.2), isNull);
    expect(subtitleTextAt(cues, 4.0), '再见');
  });
}
