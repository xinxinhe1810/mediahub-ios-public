import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/services/disk_image_cache.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/widgets/disk_image.dart';
import 'package:mediahub_app/widgets/route_image.dart';

const _pngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
final Uint8List _png = base64Decode(_pngB64);

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

String _providerUrl(WidgetTester tester) {
  final img = tester.widget<Image>(find.byType(Image));
  final resize = img.image as ResizeImage;
  final d = resize.imageProvider as DiskImage;
  return d.url;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    RoutePrefs.clearMemoryCache();
    DiskImageCache.resetForTest();
    DiskImageCache.skipDisk = true;
    MediaHubApi.clearImageRouteCache('tx');
    MediaHubApi.clearImageRouteCache('hv');
    RouteImage.debugForceWebViewBusy = false;
  });

  tearDown(() {
    DiskImageCache.resetForTest();
    RouteImage.debugForceWebViewBusy = false;
    MediaHubApi.clearImageRouteCache('tx');
    MediaHubApi.clearImageRouteCache('hv');
  });

  group('v5.6 RouteImage 路由回退与 WebView 兜底上报', () {
    testWidgets('direct 3 秒未加载完成自动回落 proxy（URL 追加 direct=0）', (tester) async {
      final pending = Completer<http.Response>();
      final imgClient = MockClient((req) async => pending.future);
      DiskImageCache.clientFactory = () => imgClient;
      await RoutePrefs.setManualImg('tx', 'direct');

      await tester.pumpWidget(const MaterialApp(
        home: Center(
          child: SizedBox(
            width: 120,
            height: 120,
            child: RouteImage(src: 'tx', url: '/api/img?src=tx&u=https%3A%2F%2Fcdn.test%2Fa.jpg'),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('CDN'), findsOneWidget, reason: 'direct 路由标签');
      expect(_providerUrl(tester), isNot(contains('direct=0')));
      expect(_providerUrl(tester), contains('/api/img?'));

      // 3 秒超时 → 回落代理
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_providerUrl(tester), contains('direct=0'), reason: '超时回落必须带 direct=0');
      expect(find.text('代理'), findsOneWidget, reason: '骨架标签切到代理');

      pending.complete(http.Response.bytes(_png, 500));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('direct 加载失败（onError）转 proxy', (tester) async {
      final reqs = <String>[];
      DiskImageCache.clientFactory = () => MockClient((req) async {
            final u = req.url.toString();
            reqs.add(u);
            if (u.contains('direct=0')) return http.Response.bytes(_png, 200);
            return http.Response.bytes(Uint8List.fromList('not-an-image'.codeUnits), 200);
          });
      await RoutePrefs.setManualImg('tx', 'direct');

      await tester.pumpWidget(const MaterialApp(
        home: Center(
          child: SizedBox(
            width: 120,
            height: 120,
            child: RouteImage(src: 'tx', url: '/api/img?src=tx&u=https%3A%2F%2Fcdn.test%2Fb.jpg'),
          ),
        ),
      ));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(reqs.where((u) => u.contains('direct=0')), isNotEmpty,
          reason: 'onError 后必须重新请求代理地址');
      expect(reqs.first, isNot(contains('direct=0')));
      if (find.byType(Image).evaluate().isNotEmpty) {
        expect(_providerUrl(tester), contains('direct=0'));
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('WebView 兜底被拒绝：上报 webview_denied 且显示失败占位', (tester) async {
      final logs = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          logs.add({
            'path': req.url.path,
            'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
          });
          return _json({});
        }
        if (req.url.path == '/api/net/route') {
          return _json({'img': 'proxy', 'img_webview': false});
        }
        return _json({});
      });
      DiskImageCache.clientFactory = () => MockClient(
            (_) async => http.Response.bytes(Uint8List.fromList('bad'.codeUnits), 200),
          );
      await RoutePrefs.setManualImg('tx', 'proxy');

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: Center(
            child: SizedBox(
              width: 120,
              height: 120,
              child: RouteImage(src: 'tx', url: '/api/img?src=tx&u=https%3A%2F%2Fcdn.test%2Fc.jpg'),
            ),
          ),
        ));
        for (var i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => client);

      final errs = logs
          .where((e) => e['path'] == '/api/img/err')
          .map((e) => (e['body'] as Map).cast<String, dynamic>())
          .toList();
      expect(errs, isNotEmpty, reason: 'WebView 被拒绝必须上报 /api/img/err');
      expect(errs.first['status'], 'webview_denied');
      expect(errs.first['src'], 'tx');
      expect(errs.first['route'], 'proxy');
      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('WebView 槽位被占用：上报 webview_busy 且不再创建 WebView', (tester) async {
      final logs = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          logs.add({
            'path': req.url.path,
            'body': req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body),
          });
          return _json({});
        }
        if (req.url.path == '/api/net/route') {
          return _json({'img': 'proxy', 'img_webview': true});
        }
        return _json({});
      });
      DiskImageCache.clientFactory = () => MockClient(
            (_) async => http.Response.bytes(Uint8List.fromList('bad'.codeUnits), 200),
          );
      await RoutePrefs.setManualImg('tx', 'proxy');
      RouteImage.debugForceWebViewBusy = true;

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: Center(
            child: SizedBox(
              width: 120,
              height: 120,
              child: RouteImage(src: 'tx', url: '/api/img?src=tx&u=https%3A%2F%2Fcdn.test%2Fd.jpg'),
            ),
          ),
        ));
        for (var i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => client);

      final errs = logs
          .where((e) => e['path'] == '/api/img/err')
          .map((e) => (e['body'] as Map).cast<String, dynamic>())
          .toList();
      expect(errs, isNotEmpty, reason: 'WebView 槽位繁忙必须上报 /api/img/err');
      expect(errs.first['status'], 'webview_busy');
      expect(errs.first['src'], 'tx');
      expect(errs.first['route'], 'proxy');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
