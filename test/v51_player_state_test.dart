import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';

MhVideoController _fakeCtrl() {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
  c.value.duration = const Duration(milliseconds: 100000);
  c.value.position = const Duration(seconds: 10);
  c.value.size = const Size(1280, 720);
  return c;
}

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

http.Response _playInfo(String url, {String route = 'direct'}) => _json({
      'url': url,
      'route': route,
      'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    DetailPage.debugWarmHook = null;
  });

  group('v5.1 播放器文案/状态分离', () {
    test('cachedPlayInfo 同步读内存缓存，key 与 playInfo 一致；清缓存后为 null', () async {
      var hits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          hits++;
          return _playInfo('https://cdn.test/v$hits.m3u8');
        }
        return _json({});
      });
      expect(MediaHubApi.cachedPlayInfo('tx', 'v1', ep: 2, epid: 'e2'), isNull);
      await http.runWithClient(() async {
        final info = await MediaHubApi.instance.playInfo('tx', 'v2', ep: 2, epid: 'e2');
        expect(info.url, 'https://cdn.test/v1.m3u8');
        final cached = MediaHubApi.cachedPlayInfo('tx', 'v2', ep: 2, epid: 'e2');
        expect(cached, isNotNull);
        expect(cached!.url, info.url);
        expect(cached.route, info.route);
        expect(MediaHubApi.cachedPlayInfo('tx', 'v2', ep: 1, epid: 'e2'), isNull, reason: 'ep 参与 key');
        expect(MediaHubApi.cachedPlayInfo('tx', 'v2', ep: 2, epid: 'e2', forceProxy: true), isNull,
            reason: '手动线路参数参与 key');
      }, () => client);
      expect(hits, 1);
      MediaHubPlayInfoApi.clearCache();
      expect(MediaHubApi.cachedPlayInfo('tx', 'v2', ep: 2, epid: 'e2'), isNull);
    });

    testWidgets('url 已有加载首片显示「正在加载视频…」，不再显示「解析线路」', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final gate = Completer<void>();
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) => gate.future;
      await tester.pumpWidget(const MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '已有链接',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('正在加载视频…'), findsOneWidget);
      expect(find.text('正在解析播放线路…'), findsNothing);
      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在加载视频…'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('url 为空等 playInfo 时才显示「正在解析播放线路…」', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final gate = Completer<void>();
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          await gate.future;
          return _playInfo('https://cdn.test/ready.m3u8');
        }
        return _json({});
      });
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(url: '', title: '待解析', sourceName: '测试源', src: 'cpt', id: 'v1'),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('正在解析播放线路…'), findsOneWidget);
        expect(find.text('正在加载视频…'), findsNothing);
        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('正在解析播放线路…'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('详情页命中缓存直接把 url 传进 PlayerPage 即播；返回后重新预热', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var warmCalls = 0;
      final gate = Completer<void>();
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) => gate.future;
      DetailPage.debugWarmHook = (_) async {
        warmCalls++;
      };
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          return _json({
            'id': '9001',
            'title': '缓存即播',
            'cover': '/api/covers/x.jpg',
            'playable': true,
            'eps': [
              {'id': 'a', 'ep': 1, 'title': '第 1 集'}
            ],
          });
        }
        if (req.url.path == '/api/s/m3u8') {
          return _playInfo('https://cdn.test/pre.m3u8');
        }
        return _json({});
      });
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: cpt, item: const MediaItem(id: '9001', title: '缓存即播', cover: '', src: 'cpt', type: 'image')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pump(const Duration(milliseconds: 80));
        expect(MediaHubApi.cachedPlayInfo('cpt', '9001', ep: 1, epid: 'a'), isNotNull, reason: '详情预热写入缓存');
        expect(warmCalls, 1);

        tester.widget<FilledButton>(find.widgetWithText(FilledButton, '立即播放')).onPressed!();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(find.byType(PlayerPage), findsOneWidget);
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.url, 'https://cdn.test/pre.m3u8', reason: '命中缓存直接传 url 即播');
        expect(page.route, 'direct');
        expect(find.text('正在加载视频…'), findsOneWidget);
        expect(find.text('正在解析播放线路…'), findsNothing);

        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        Navigator.of(tester.element(find.byType(PlayerPage))).pop({'ep': 1});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(warmCalls, greaterThanOrEqualTo(2), reason: '从播放器返回后重新预热当前集');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}
