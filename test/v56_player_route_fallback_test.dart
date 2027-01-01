import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/client_resolver.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';

MhVideoController _fakeCtrl() {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 30);
  c.value.size = const Size(1280, 720);
  return c;
}

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    ClientResolver.instance.loadRulesFromJson({'rules': const []});
    ClientResolver.instance.recordSuccess('tx');
    ClientResolver.instance.recordSuccess('hv');
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
  });

  group('v5.6 播放器起播回落 / 重试 / 换线 / 客户端直连', () {
    testWidgets('direct 起播失败自动回落 proxy：m3u8 带 force_proxy=1，胶囊显示 NAS 代理', (tester) async {
      _setPhone(tester);
      var initCalls = 0;
      final created = <String>[];
      PlayerPage.debugControllerFactory = (url, _, __) {
        created.add(url);
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {
        initCalls++;
        if (initCalls == 1) throw StateError('direct init failed');
      };
      String? openedUrl;
      Map<String, String>? openedHeaders;
      PlayerPage.debugOpenUrlHook = (_, url, headers) async {
        openedUrl = url;
        openedHeaders = headers;
      };

      await tester.pumpWidget(const MaterialApp(
        home: PlayerPage(
          url: 'https://cdn.test/direct.m3u8',
          title: '回落',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          route: 'direct',
          headers: {'Referer': 'https://origin.test/'},
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(openedUrl, isNotNull, reason: 'direct 失败必须自动回落到代理');
      final uri = Uri.parse(openedUrl!);
      expect(uri.path, '/api/s/m3u8');
      expect(uri.queryParameters['src'], 'tx');
      expect(uri.queryParameters['id'], '1');
      expect(uri.queryParameters['ep'], '1');
      expect(uri.queryParameters['force_proxy'], '1', reason: '回落代理必须显式 force_proxy=1');
      expect(openedUrl, isNot(contains('direct.m3u8')));
      expect(openedHeaders, isEmpty);
      expect(find.textContaining('线路 · NAS 代理'), findsOneWidget);
      expect(find.byKey(const ValueKey('player-retry')), findsNothing);
      expect(created.length, 1, reason: 'openUrl 成功复用原控制器，不重建');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('direct/proxy 双失败进入错误态；点「重试」重建控制器并恢复播放', (tester) async {
      _setPhone(tester);
      var initCalls = 0;
      final created = <String>[];
      PlayerPage.debugControllerFactory = (url, _, __) {
        created.add(url);
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {
        initCalls++;
        if (initCalls <= 2) throw StateError('init failed');
      };
      PlayerPage.debugOpenUrlHook = (_, __, ___) async {
        throw StateError('fallback open failed');
      };

      await tester.pumpWidget(const MaterialApp(
        home: PlayerPage(
          url: 'https://cdn.test/direct.m3u8',
          title: '双失败',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          route: 'direct',
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('播放失败，稍后重试'), findsOneWidget);
      expect(find.byKey(const ValueKey('player-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('player-switch-route')), findsOneWidget);
      expect(initCalls, 2, reason: '直连失败一次 + 回落代理再失败一次');
      expect(find.textContaining('线路 · NAS 代理'), findsOneWidget);

      // 重试成功
      await tester.tap(find.byKey(const ValueKey('player-retry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(initCalls, 3);
      expect(find.text('播放失败，稍后重试'), findsNothing);
      expect(find.byKey(const ValueKey('player-retry')), findsNothing);
      expect(find.textContaining('线路 · NAS 代理'), findsOneWidget);
      expect(created.length, 3);
      expect(created.last, isNot(contains('direct.m3u8')));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('错误态「换一条线路」：proxy→direct 请求带 force_direct=1 并切到直连', (tester) async {
      _setPhone(tester);
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.path == '/api/s/m3u8') {
          final forceDirect = req.url.queryParameters['force_direct'] == '1';
          return _json({
            'url': forceDirect ? 'https://cdn.test/switch.m3u8' : 'https://cdn.test/proxy.m3u8',
            'route': forceDirect ? 'direct' : 'proxy',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      var initCalls = 0;
      final created = <String>[];
      PlayerPage.debugControllerFactory = (url, _, __) {
        created.add(url);
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {
        initCalls++;
        if (initCalls == 1) throw StateError('proxy init failed');
      };

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(
            url: 'https://cdn.test/proxy.m3u8',
            title: '换线',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            route: 'proxy',
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey('player-switch-route')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('player-switch-route')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
      }, () => client);

      final m3u8 = reqs.where((u) => u.path == '/api/s/m3u8').toList();
      expect(m3u8, isNotEmpty, reason: '换线必须重新 playInfo');
      expect(m3u8.any((u) => u.queryParameters['force_direct'] == '1'), isTrue);
      expect(m3u8.every((u) => u.queryParameters['force_proxy'] == null), isTrue);
      expect(await RoutePrefs.manualVideo('tx'), 'direct');
      expect(find.text('播放失败，稍后重试'), findsNothing);
      expect(find.textContaining('线路 · 直连 CDN'), findsOneWidget);
      expect(created.last, endsWith('switch.m3u8'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('线路面板选 NAS 代理：playInfo 带 force_proxy=1，胶囊切到 NAS 代理手动态', (tester) async {
      _setPhone(tester);
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.path == '/api/s/m3u8') {
          final forceProxy = req.url.queryParameters['force_proxy'] == '1';
          return _json({
            'url': forceProxy ? 'https://cdn.test/manual-proxy.m3u8' : 'https://cdn.test/direct.m3u8',
            'route': forceProxy ? 'proxy' : 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      final created = <String>[];
      PlayerPage.debugControllerFactory = (url, _, __) {
        created.add(url);
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {};

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(
            url: 'https://cdn.test/direct.m3u8',
            title: '选线',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            route: 'direct',
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.textContaining('线路 · 直连 CDN'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('player-route-pill')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('route-opt-proxy')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
      }, () => client);

      final m3u8 = reqs.where((u) => u.path == '/api/s/m3u8').toList();
      expect(m3u8, isNotEmpty);
      expect(m3u8.any((u) => u.queryParameters['force_proxy'] == '1'), isTrue);
      expect(await RoutePrefs.manualVideo('tx'), 'proxy');
      expect(created.last, endsWith('manual-proxy.m3u8'));
      expect(find.textContaining('线路 · NAS 代理'), findsOneWidget);
      expect(find.textContaining('NAS 代理 ⇄'), findsOneWidget, reason: '手动线路胶囊带 ⇄');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('选「客户端直连」成功：走端侧解析，胶囊/偏好切到 client', (tester) async {
      _setPhone(tester);
      ClientResolver.instance.loadRulesFromJson({
        'rules': [
          {
            'source': 'tx',
            'enabled': true,
            'allowedHosts': ['cdn.test'],
            'play': {
              'urlTemplate': 'https://cdn.test/play?id={id}&ep={ep}',
              'extract': {'type': 'json_path', 'expr': 'url'},
            },
          }
        ]
      });
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.host == 'cdn.test' && req.url.path == '/play') {
          return _json({'url': 'https://media.test/client.m3u8'});
        }
        if (req.url.path == '/api/s/m3u8') {
          return _json({'url': 'https://cdn.test/backend.m3u8', 'route': 'proxy'});
        }
        return _json({});
      });
      final created = <String>[];
      PlayerPage.debugControllerFactory = (url, _, __) {
        created.add(url);
        return _fakeCtrl();
      };
      PlayerPage.debugInitializeHook = (_) async {};

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(
            url: 'https://cdn.test/direct.m3u8',
            title: '客户端',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            route: 'direct',
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('player-route-pill')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('route-opt-client')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('route-opt-client')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
      }, () => client);

      expect(reqs.any((u) => u.host == 'cdn.test' && u.path == '/play'), isTrue,
          reason: '客户端直连必须由端侧规则解析');
      expect(reqs.where((u) => u.path == '/api/s/m3u8'), isEmpty,
          reason: '端侧解析成功不应再回源 /api/s/m3u8');
      expect(await RoutePrefs.manualVideo('tx'), 'client');
      expect(created.last, endsWith('client.m3u8'));
      expect(find.textContaining('线路 · 客户端直连'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('客户端直连：无规则时面板不展示该选项；规则缺失时选择直接提示且不改线路/偏好', (tester) async {
      _setPhone(tester);
      final reqs = <Uri>[];
      final client = MockClient((req) async {
        reqs.add(req.url);
        if (req.url.host == 'cdn.test' && req.url.path == '/play') {
          return _json({'url': 'https://media.test/client.m3u8'});
        }
        if (req.url.path == '/api/s/m3u8') {
          return _json({'url': 'https://cdn.test/backend.m3u8', 'route': 'proxy'});
        }
        return _json({});
      });
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(
            url: 'https://cdn.test/direct.m3u8',
            title: '不支持',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            route: 'direct',
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // 无规则：面板不出现客户端直连
        await tester.tap(find.byKey(const ValueKey('player-route-pill')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('route-opt-client')), findsNothing);
        expect(find.byKey(const ValueKey('route-opt-proxy')), findsOneWidget);
        // 关闭面板（点外部区域）
        await tester.tapAt(const Offset(187, 40));
        await tester.pumpAndSettle();

        // 规则加载后选项出现；若点击前规则失效（不支持），守卫必须直接拒绝
        ClientResolver.instance.loadRulesFromJson({
          'rules': [
            {
              'source': 'tx',
              'enabled': true,
              'allowedHosts': ['cdn.test'],
              'play': {
                'urlTemplate': 'https://cdn.test/play?id={id}&ep={ep}',
                'extract': {'type': 'json_path', 'expr': 'url'},
              },
            }
          ]
        });
        await tester.tap(find.byKey(const ValueKey('player-route-pill')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('route-opt-client')), findsOneWidget);
        ClientResolver.instance.loadRulesFromJson({'rules': const []});
        await tester.tap(find.byKey(const ValueKey('route-opt-client')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 200));
      }, () => client);

      expect(reqs.where((u) => u.path == '/api/s/m3u8'), isEmpty, reason: '不支持时不应回源 playInfo');
      expect(await RoutePrefs.manualVideo('tx'), isNull, reason: '不支持时不能写 client 偏好');
      expect(find.textContaining('线路 · 直连 CDN'), findsOneWidget);
      expect(find.textContaining('该源不支持客户端直连'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
