import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/player/local_hls_proxy.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('master playlist 按 BANDWIDTH/RESOLUTION 选子清单，warm 写入代理缓存', () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var segHits = 0;
    var lowHits = 0;
    upstream.listen((req) async {
      final p = req.uri.path;
      if (p == '/master.m3u8') {
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow.m3u8\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=4500000,RESOLUTION=1920x1080\nhigh.m3u8\n');
        await req.response.close();
      } else if (p == '/low.m3u8') {
        lowHits++;
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\n#EXTINF:2,\nlow0.ts\n');
        await req.response.close();
      } else if (p == '/high.m3u8') {
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\n#EXTINF:2,\nseg0.ts\n#EXTINF:2,\nseg1.ts\n');
        await req.response.close();
      } else if (p == '/seg0.ts' || p == '/seg1.ts') {
        segHits++;
        req.response.add(List<int>.filled(32, p == '/seg0.ts' ? 7 : 9));
        await req.response.close();
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });

    final proxy = LocalHlsProxy.instance;
    final tmp = await Directory.systemTemp.createTemp('mh_hls_warm_');
    LocalHlsProxy.cacheDirOverride = tmp.path;
    await proxy.close();
    final master = 'http://127.0.0.1:${upstream.port}/master.m3u8';
    await proxy.warm(master, {'Referer': 'https://example.test/'});
    expect(lowHits, 0, reason: '1080 上限应选择 high 子清单');
    expect(segHits, 2, reason: 'warm 应把前两片写进代理缓存');

    // 用包装后的 high 子清单拿分片，应命中缓存不再回源
    final wrapped = await proxy.wrap('http://127.0.0.1:${upstream.port}/high.m3u8',
        {'Referer': 'https://example.test/'});
    final client = HttpClient();
    final r1 = await (await client.getUrl(Uri.parse(wrapped))).close();
    final text = await utf8.decoder.bind(r1).join();
    final segLine = text.split('\n').map((x) => x.trim()).lastWhere((x) => x.isNotEmpty && !x.startsWith('#'));
    final r2 = await (await client.getUrl(Uri.parse(segLine))).close();
    final bytes = await r2.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    expect(bytes.length, 32);
    expect(segHits, 2, reason: 'playback 应命中 warm 写入的缓存');

    // Range 请求走缓存切片
    final req = await client.getUrl(Uri.parse(segLine));
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-9');
    final r3 = await req.close();
    expect(r3.statusCode, HttpStatus.partialContent);
    final slice = await r3.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    expect(slice.length, 10);
    expect(slice.every((b) => b == bytes[0]), isTrue);

    client.close(force: true);
    await proxy.close();
    await upstream.close(force: true);
    LocalHlsProxy.cacheDirOverride = null;
    try { await tmp.delete(recursive: true); } catch (_) {}
  });

  test('大分片（>3MB）走流式转发且不进缓存', () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var hits = 0;
    final big = List<int>.filled(3 * 1024 * 1024 + 1024, 5);
    upstream.listen((req) async {
      if (req.uri.path == '/big.ts') {
        hits++;
        req.response.headers.contentLength = big.length;
        req.response.add(big);
        await req.response.close();
      } else if (req.uri.path == '/index.m3u8') {
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\n#EXTINF:10,\nbig.ts\n');
        await req.response.close();
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });
    final proxy = LocalHlsProxy.instance;
    final tmp = await Directory.systemTemp.createTemp('mh_hls_big_');
    LocalHlsProxy.cacheDirOverride = tmp.path;
    await proxy.close();
    final wrapped = await proxy.wrap('http://127.0.0.1:${upstream.port}/index.m3u8', const {});
    final client = HttpClient();
    final pr = await (await client.getUrl(Uri.parse(wrapped))).close();
    final text = await utf8.decoder.bind(pr).join();
    final seg = text.split('\n').map((x) => x.trim()).lastWhere((x) => x.isNotEmpty && !x.startsWith('#'));
    final r1 = await (await client.getUrl(Uri.parse(seg))).close();
    var n = 0;
    await for (final c in r1) { n += c.length; }
    expect(n, big.length);
    // 第二次请求仍回源（超缓存上限不入缓存）
    final r2 = await (await client.getUrl(Uri.parse(seg))).close();
    await r2.drain<void>();
    expect(hits, 2);
    client.close(force: true);
    await proxy.close();
    await upstream.close(force: true);
    LocalHlsProxy.cacheDirOverride = null;
    try { await tmp.delete(recursive: true); } catch (_) {}
  });

  test('playInfo 客户端缓存命中后不重复请求后端', () async {
    var calls = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      // v4.2 起首播会先探一次端侧规则（ClientResolver），它不是播放解析请求，不计入 calls
      if (req.uri.path == '/v4/client-rules') {
        req.response.write(jsonEncode({'rules': []}));
        await req.response.close();
        return;
      }
      calls++;
      req.response.write(jsonEncode({
        'url': 'https://cdn.example.test/v.m3u8?token=1',
        'headers': {'Referer': 'https://example.test/'},
        'route': 'direct',
      }));
      await req.response.close();
    });
    final oldBase = MediaHubApi.baseUrl;
    MediaHubApi.baseUrl = 'http://127.0.0.1:${server.port}';
    MediaHubPlayInfoApi.clearCache();
    try {
      final a = await MediaHubApi.instance.playInfo('tx', '1', ep: 1);
      final b = await MediaHubApi.instance.playInfo('tx', '1', ep: 1);
      expect(calls, 1, reason: '第二次应命中客户端 LRU');
      expect(a.url, b.url);
      expect(b.route, 'direct');
      expect(b.headers['Referer'], 'https://example.test/');
      // 不同参数不能误命中
      await MediaHubApi.instance.playInfo('tx', '1', ep: 2);
      expect(calls, 2);
      // 强制代理参数也要区分 key
      await MediaHubApi.instance.playInfo('tx', '1', ep: 1, forceProxy: true);
      expect(calls, 3);
    } finally {
      MediaHubApi.baseUrl = oldBase;
      MediaHubPlayInfoApi.clearCache();
      await server.close(force: true);
    }
  });

  test('字幕二分查找与 RoutePrefs 同步缓存', () async {
    const cues = [
      SubtitleCue(0, 2, 'a'),
      SubtitleCue(2, 4, 'b'),
      SubtitleCue(4, 6, 'c'),
    ];
    expect(subtitleTextAt(cues, 0.5), 'a');
    expect(subtitleTextAt(cues, 2.0), 'b');
    expect(subtitleTextAt(cues, 5.9), 'c');
    expect(subtitleTextAt(cues, 6.0), isNull);

    SharedPreferences.setMockInitialValues({});
    RoutePrefs.clearMemoryCache();
    await RoutePrefs.setManualVideo('tx', 'proxy');
    expect(RoutePrefs.videoSync('tx'), 'proxy');
    await RoutePrefs.setManualVideo('tx', null);
    expect(RoutePrefs.videoSync('tx'), isNull);
  });
}
