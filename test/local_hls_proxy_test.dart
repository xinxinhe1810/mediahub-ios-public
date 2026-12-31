import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/player/local_hls_proxy.dart';

void main() {
  test('本地 HLS 代理重写 m3u8 并缓存分片', () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var segHits = 0;
    upstream.listen((req) async {
      final p = req.uri.path;
      if (p == '/index.m3u8') {
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n#EXTINF:2,\nseg0.ts\n');
        await req.response.close();
      } else if (p == '/key.bin') {
        req.response.add([1, 2, 3, 4]);
        await req.response.close();
      } else if (p == '/seg0.ts') {
        segHits++;
        req.response.add(List<int>.filled(16, 7));
        await req.response.close();
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });

    final proxy = LocalHlsProxy.instance;
    final tmp = await Directory.systemTemp.createTemp('mh_hls_test_');
    LocalHlsProxy.cacheDirOverride = tmp.path;
    await proxy.close();
    final src = 'http://127.0.0.1:${upstream.port}/index.m3u8';
    final wrapped = await proxy.wrap(src, {'Referer': 'https://example.test/'});
    expect(wrapped, startsWith('http://127.0.0.1:'));
    final client = HttpClient();
    final r1 = await (await client.getUrl(Uri.parse(wrapped))).close();
    final text = await utf8.decoder.bind(r1).join();
    expect(text, contains('#EXT-X-KEY'));
    expect(text, contains('127.0.0.1'));
    expect(text, isNot(contains('URI="key.bin"')));
    expect(text, isNot(contains('\nseg0.ts')));

    final segLine = text.split('\n').map((x) => x.trim()).lastWhere((x) => x.isNotEmpty && !x.startsWith('#'));
    final r2 = await (await client.getUrl(Uri.parse(segLine))).close();
    final bytes = await r2.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    expect(bytes.length, 16);
    final r3 = await (await client.getUrl(Uri.parse(segLine))).close();
    await r3.drain<void>();
    expect(segHits, 1, reason: '第二次分片请求应命中本地缓存');

    // 清掉内存缓存并重启代理，验证分片从磁盘缓存命中
    await proxy.close();
    final wrapped2 = await proxy.wrap(src, {'Referer': 'https://example.test/'});
    final r4 = await (await client.getUrl(Uri.parse(wrapped2))).close();
    final text2 = await utf8.decoder.bind(r4).join();
    final segLine2 = text2.split('\n').map((x) => x.trim()).lastWhere((x) => x.isNotEmpty && !x.startsWith('#'));
    final r5 = await (await client.getUrl(Uri.parse(segLine2))).close();
    await r5.drain<void>();
    expect(segHits, 1, reason: '磁盘命中时不应再回源');
    expect(proxy.diskHits, greaterThanOrEqualTo(1));
    client.close(force: true);
    await proxy.close();
    await upstream.close(force: true);
    try { await tmp.delete(recursive: true); } catch (_) {}
  });

  test('播放前探测/直链预热使用 HEAD，不再用 GET 拉数据', () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var heads = 0;
    var gets = 0;
    upstream.listen((req) async {
      if (req.method == 'HEAD') {
        heads++;
        req.response.statusCode = 200;
        req.response.headers.contentLength = 1024;
        await req.response.close();
      } else {
        gets++;
        req.response.statusCode = 200;
        req.response.add(List<int>.filled(64, 1));
        await req.response.close();
      }
    });
    final proxy = LocalHlsProxy.instance;
    final tmp = await Directory.systemTemp.createTemp('mh_hls_head_');
    LocalHlsProxy.cacheDirOverride = tmp.path;
    await proxy.close();
    final direct = 'http://127.0.0.1:${upstream.port}/api/ls/play?id=1';
    expect(LocalHlsProxy.isHeadProbeCandidate(direct), isTrue);
    final status = await proxy.headProbe(direct, const {'Referer': 'https://example.test/'});
    expect(status, 200);
    await proxy.warm(direct, const {'Referer': 'https://example.test/'});
    expect(heads, greaterThanOrEqualTo(2));
    expect(gets, 0, reason: '探测/预热直链不得再用 GET 拉正文');
    await proxy.close();
    await upstream.close(force: true);
    LocalHlsProxy.cacheDirOverride = null;
    try { await tmp.delete(recursive: true); } catch (_) {}
  });
}
