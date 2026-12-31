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
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';

MhVideoController _fakeCtrl(String url, {double durSec = 100, double posSec = 0, bool playing = false}) {
  final c = MhVideoController.networkUrl(Uri.parse(url));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
  c.value.duration = Duration(milliseconds: (durSec * 1000).round());
  c.value.position = Duration(milliseconds: (posSec * 1000).round());
  c.value.size = const Size(1920, 1080);
  return c;
}

http.Response _json(dynamic body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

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
    GlobalFeedPage.debugControllerFactory = null;
    GlobalFeedPage.debugPreloadAlive = 0;
    GlobalFeedPage.debugPreloadPeak = 0;
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    GlobalFeedPage.debugControllerFactory = null;
    DetailPage.debugWarmHook = null;
  });

  group('v4.6 推荐流下一条真预加载（只保留 1 个控制器）', () {
    MockClient feedClient() {
      return MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/rec/feed') {
          return _json({
            'items': [
              {'id': '1', 'title': '视频一', 'src': 'tx', 'type': 'video', 'cover': ''},
              {'id': '2', 'title': '视频二', 'src': 'tx', 'type': 'video', 'cover': ''},
              {'id': '3', 'title': '视频三', 'src': 'tx', 'type': 'video', 'cover': ''},
            ]
          });
        }
        if (p == '/api/s/detail') {
          final id = req.url.queryParameters['id'] ?? '';
          return _json({
            'id': id,
            'title': '视频$id',
            'playable': true,
            'eps': [
              {'ep': 1, 'id': 'e$id'}
            ],
            'lines': [
              {'id': 'L$id', 'name': '线路1'}
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          final id = req.url.queryParameters['id'] ?? '';
          return _json({
            'url': 'https://cdn.test/$id.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
    }

    testWidgets('只保 1 个预加载控制器，轮到下一条直接复用，切 tab/离开释放', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final created = <MhVideoController>[];
      GlobalFeedPage.debugControllerFactory = (url, _) {
        final c = _fakeCtrl(url);
        created.add(c);
        return c;
      };

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }

        // 当前条已起播 + 唯一一个下一条预加载控制器（未播放）
        expect(created.any((c) => c.value.isPlaying), isTrue, reason: '当前条自动播放');
        expect(GlobalFeedPage.debugPreloadAlive, 1, reason: '同一时刻只保留 1 个预加载控制器');
        expect(GlobalFeedPage.debugPreloadPeak, 1, reason: '峰值不得超过 1 个');
        final preloaded = created.where((c) => c.url.contains('/2.m3u8')).toList();
        expect(preloaded.length, 1, reason: '下一条（id=2）已被真预加载');
        expect(preloaded.first.value.isPlaying, isFalse, reason: '预加载控制器不自动播放');

        // 上滑到下一条：直接复用预加载控制器，再为 id=3 预加载
        await tester.drag(find.byType(PageView), const Offset(0, -600));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        expect(GlobalFeedPage.debugPreloadPeak, 1, reason: '切换后仍最多 1 个真实预加载控制器');
        expect(GlobalFeedPage.debugPreloadAlive, 1, reason: '切换后为新的下一条预加载');
        expect(created.where((c) => c.url.contains('/2.m3u8')).length, 1,
            reason: '轮到下一条时复用预加载控制器，不重复创建');
        expect(created.where((c) => c.url.contains('/3.m3u8')).length, 1,
            reason: '为新的下一条创建 1 个预加载控制器');

        // 切到其它底栏 tab：释放预加载控制器
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage(active: false)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(GlobalFeedPage.debugPreloadAlive, 0, reason: '切 tab 必须释放预加载控制器');

        // 回到推荐流：重新预加载
        await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage(active: true)));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        expect(GlobalFeedPage.debugPreloadAlive, 1, reason: '回到推荐流重新预加载下一条');
        expect(GlobalFeedPage.debugPreloadPeak, 1);
      }, () => feedClient());

      // 销毁页面：释放预加载控制器
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 60));
      expect(GlobalFeedPage.debugPreloadAlive, 0, reason: '离开页面释放预加载控制器');
    });
  });

  group('v4.6 详情页进入即预加载 + 临时 tag', () {
    testWidgets('tag 预加载中 → 可立即播放，点播放命中 playInfo 缓存不重复回源', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final warmGate = Completer<void>();
      var warmCalls = 0;
      var m3u8Hits = 0;
      final hooks = <PlayInfo>[];
      DetailPage.debugWarmHook = (info) async {
        warmCalls++;
        hooks.add(info);
        await warmGate.future;
      };
      PlayerPage.debugControllerFactory = (url, _, __) => _fakeCtrl(url);
      PlayerPage.debugInitializeHook = (_) async {};

      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': '9001',
            'title': '预加载详情',
            'playable': true,
            'eps': [
              {'id': 'e1', 'ep': 1, 'title': '第 1 集'}
            ],
            'lines': [
              {'id': 'L1', 'name': '线路1'}
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          m3u8Hits++;
          return _json({
            'url': 'https://cdn.test/d.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });

      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: tx, item: const MediaItem(id: '9001', title: '预加载详情', cover: '', src: 'tx')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 20));

        // 进页即显示「⚡ 预加载中」，且已解析 playInfo（1 次）
        expect(find.text('⚡ 预加载中'), findsOneWidget);
        expect(m3u8Hits, 1, reason: '进详情即解析 playInfo');
        expect(warmCalls, 1, reason: '解析后立即预热首片/首两片');

        // 预热完成 → 就绪 tag
        warmGate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('⚡ 可立即播放'), findsOneWidget);
        expect(find.text('⚡ 预加载中'), findsNothing);
        expect(m3u8Hits, 1);

        // 点播放：播放器复用缓存的 playInfo，不再回源
        await tester.tap(find.text('立即播放'));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byType(PlayerPage), findsOneWidget);
        expect(m3u8Hits, 1, reason: '点播放命中缓存，不重复请求 playInfo');
        expect(GlobalFeedPage.debugPreloadAlive, 0);
      }, () => client);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('就绪 tag 短暂显示后淡出，图集/不可播放内容不显示 tag', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var warmCalls = 0;
      DetailPage.debugWarmHook = (_) async {
        warmCalls++;
      };
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': '77',
            'title': '图集',
            'playable': false,
            'imgs': ['https://img.test/1.jpg'],
          });
        }
        return _json({});
      });
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: cpt, item: const MediaItem(id: '77', title: '图集', cover: '', src: 'cpt', type: 'image')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byKey(const ValueKey('detail-preload-tag')), findsNothing);
        expect(find.text('⚡ 预加载中'), findsNothing);
        expect(warmCalls, 0, reason: '不可播放内容不做视频预热');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('可播放内容就绪 tag 1 秒后淡出隐藏', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      DetailPage.debugWarmHook = (_) async {};
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': '9002',
            'title': '淡出测试',
            'playable': true,
            'eps': [
              {'id': 'e1', 'ep': 1}
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          return _json({
            'url': 'https://cdn.test/fade.m3u8',
            'route': 'direct',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        return _json({});
      });
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: tx, item: const MediaItem(id: '9002', title: '淡出测试', cover: '', src: 'tx')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('⚡ 可立即播放'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const ValueKey('detail-preload-tag')), findsNothing, reason: '就绪 tag 短暂显示后淡出');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
