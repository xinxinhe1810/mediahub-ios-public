import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/global_feed_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/widgets/feed_view.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

MhVideoController _fakeCtrl(String url, {bool initialized = true}) {
  final c = MhVideoController.networkUrl(Uri.parse(url));
  c.value.isInitialized = initialized;
  c.value.isPlaying = false;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 10);
  c.value.size = const Size(1280, 720);
  return c;
}

MockClient _multiEpClient(List<Map<String, String>> playReqs, {int epCount = 3}) {
  return MockClient((req) async {
    final p = req.url.path;
    if (p == '/api/rec/feed') {
      return _json({
        'items': [
          {'id': '9001', 'title': '多集视频', 'src': 'tx', 'type': 'video', 'cover': ''},
        ]
      });
    }
    if (p == '/api/s/detail') {
      final id = req.url.queryParameters['id'] ?? '';
      return _json({
        'id': id,
        'title': '多集视频',
        'playable': true,
        'eps': [
          for (var i = 1; i <= epCount; i++) {'id': 'e$i', 'ep': i, 'title': '第 $i 集'}
        ],
        'lines': const [],
      });
    }
    if (p == '/api/s/m3u8') {
      playReqs.add(Map<String, String>.from(req.url.queryParameters));
      final ep = req.url.queryParameters['ep'] ?? '1';
      return _json({
        'url': 'https://cdn.test/ep$ep.m3u8',
        'route': 'direct',
        'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
      });
    }
    if (p == '/api/taste/bans') return _json(const []);
    return _json({});
  });
}

Future<void> _settle(WidgetTester tester, {int rounds = 8}) async {
  await tester.pump();
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    FeedView.debugControllerFactory = null;
    FeedView.debugInitializeHook = null;
    FeedView.debugNearEndPreloads = 0;
    FeedView.debugAutoNextSwitches = 0;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
    FeedView.clearEpisodeMemoryForTest();
  });

  tearDown(() {
    FeedView.debugControllerFactory = null;
    FeedView.debugInitializeHook = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
  });

  testWidgets('v5.12 ① 多集推荐流：选集入口不在底部玻璃条；切集发新 ep 请求且旧集继续播', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final playReqs = <Map<String, String>>[];
    final created = <String, List<MhVideoController>>{};
    final gate = Completer<void>();
    FeedView.debugInitializeHook = (c) async {
      if (c.url.contains('ep2.m3u8')) {
        await gate.future;
      }
      c.value.isInitialized = true;
    };
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url, initialized: !url.contains('ep2.m3u8'));
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await _settle(tester);

      // 选集入口：右侧按钮 + 信息区集号，均不在底部控制条内
      expect(find.byKey(const ValueKey('feed-episode-btn')), findsOneWidget, reason: '全屏内有选集入口');
      expect(find.byKey(const ValueKey('feed-episode-entry')), findsOneWidget);
      expect(find.text('第 1 集 / 共 3 集'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(FeedBottomControls), matching: find.byKey(const ValueKey('feed-episode-btn'))),
        findsNothing,
        reason: '选集入口不得放进底部玻璃条/底部控制条',
      );
      final ep1 = created['https://cdn.test/ep1.m3u8']!.first;
      expect(ep1.value.isPlaying, isTrue, reason: '当前集自动播放');

      // 打开半屏选集面板
      await tester.tap(find.byKey(const ValueKey('feed-episode-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('feed-episode-sheet')), findsOneWidget);
      expect(find.byKey(const ValueKey('feed-episode-2')), findsOneWidget);

      // 选第 2 集：新集加载中，旧集继续播放、集号不变
      await tester.tap(find.byKey(const ValueKey('feed-episode-2')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 60));
      expect(playReqs.any((q) => q['ep'] == '2' && q['epid'] == 'e2'), isTrue,
          reason: '切集触发新 ep 请求（带 epid）');
      expect(find.textContaining('正在加载第 2 集'), findsOneWidget, reason: '局部 loading 提示');
      expect(ep1.value.isPlaying, isTrue, reason: '新集就绪前旧集继续播不中断');
      expect(
        find.descendant(of: find.byKey(const ValueKey('feed-episode-entry')), matching: find.text('第 1 集 / 共 3 集')),
        findsOneWidget,
        reason: '切集完成前仍显示旧集号',
      );

      // 新集就绪后切换
      gate.complete();
      await _settle(tester);
      expect(find.text('第 2 集 / 共 3 集'), findsOneWidget, reason: '切集完成显示新集号');
      final ep2 = created['https://cdn.test/ep2.m3u8']!.first;
      expect(ep2.value.isPlaying, isTrue, reason: '新集起播');
      expect(ep1.value.isPlaying, isFalse, reason: '旧集暂停');
      expect(find.textContaining('正在加载第 2 集'), findsNothing, reason: 'loading 提示清除');
    }, () => _multiEpClient(playReqs));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.12 ① 切集失败：保留旧集继续播放并轻提示', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final playReqs = <Map<String, String>>[];
    final created = <String, List<MhVideoController>>{};
    FeedView.debugInitializeHook = (c) async {
      if (c.url.contains('ep2.m3u8')) {
        throw StateError('init failed');
      }
      c.value.isInitialized = true;
    };
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url, initialized: !url.contains('ep2.m3u8'));
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await _settle(tester);
      final ep1 = created['https://cdn.test/ep1.m3u8']!.first;
      expect(ep1.value.isPlaying, isTrue);

      await tester.tap(find.byKey(const ValueKey('feed-episode-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('feed-episode-2')));
      await _settle(tester);

      expect(find.text('第 1 集 / 共 3 集'), findsOneWidget, reason: '失败保留旧集');
      expect(ep1.value.isPlaying, isTrue, reason: '旧集继续播放');
      expect(find.textContaining('切换失败'), findsOneWidget, reason: '轻提示切集失败');
    }, () => _multiEpClient(playReqs));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.12 ② 播完自动下一集（autoNext 开）；最后一集停住不循环', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final playReqs = <Map<String, String>>[];
    final created = <String, List<MhVideoController>>{};
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url);
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await _settle(tester);
      final ep1 = created['https://cdn.test/ep1.m3u8']!.first;
      expect(ep1.value.isPlaying, isTrue);

      // 第 1 集播完 → 自动切第 2 集
      ep1.value.completed = true;
      ep1.value.isPlaying = false;
      ep1.notifyForTesting();
      await _settle(tester);
      expect(FeedView.debugAutoNextSwitches, 1, reason: '播完自动下一集');
      expect(playReqs.any((q) => q['ep'] == '2'), isTrue, reason: '请求下一集播放信息');
      expect(find.text('第 2 集 / 共 3 集'), findsOneWidget);
      final ep2 = created['https://cdn.test/ep2.m3u8']!.first;
      expect(ep2.value.isPlaying, isTrue, reason: '下一集自动起播');

      // 切到最后一集：播完不循环、不再自动切
      ep2.value.completed = true;
      ep2.value.isPlaying = false;
      ep2.notifyForTesting();
      await _settle(tester);
      expect(FeedView.debugAutoNextSwitches, 2);
      expect(find.text('第 3 集 / 共 3 集'), findsOneWidget);
      final ep3 = created['https://cdn.test/ep3.m3u8']!.first;
      ep3.value.completed = true;
      ep3.value.isPlaying = false;
      ep3.notifyForTesting();
      await _settle(tester);
      expect(FeedView.debugAutoNextSwitches, 2, reason: '最后一集不循环、不生成下一集');
      expect(playReqs.any((q) => q['ep'] == '4'), isFalse);
      expect(find.text('第 3 集 / 共 3 集'), findsOneWidget);
      expect(ep3.value.isPlaying, isFalse, reason: '最后一集播完停住');
    }, () => _multiEpClient(playReqs, epCount: 3));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.12 ② autoNext 关闭：播完停在结尾不切集', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    PlaybackSettings.autoNext = false;

    final playReqs = <Map<String, String>>[];
    final created = <String, List<MhVideoController>>{};
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url);
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await _settle(tester);
      final ep1 = created['https://cdn.test/ep1.m3u8']!.first;
      ep1.value.completed = true;
      ep1.value.isPlaying = false;
      ep1.notifyForTesting();
      await _settle(tester);
      expect(FeedView.debugAutoNextSwitches, 0);
      expect(find.text('第 1 集 / 共 3 集'), findsOneWidget, reason: '关闭连播停在结尾');
      expect(playReqs.any((q) => q['ep'] == '2'), isFalse);
    }, () => _multiEpClient(playReqs));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });


  testWidgets('v5.12 单集内容：feed 与全屏播放器都不显示选集入口/上下集按钮，且不自动切集', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final playReqs = <Map<String, String>>[];
    final created = <String, List<MhVideoController>>{};
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url);
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await _settle(tester);
      expect(find.byKey(const ValueKey('feed-episode-btn')), findsNothing, reason: '单集不显示选集入口');
      expect(find.byKey(const ValueKey('feed-episode-entry')), findsNothing, reason: '单集不显示集号入口');
      expect(find.textContaining('共 1 集'), findsNothing);
      final c = created['https://cdn.test/ep1.m3u8']!.first;
      c.value.completed = true;
      c.value.isPlaying = false;
      c.notifyForTesting();
      await _settle(tester);
      expect(FeedView.debugAutoNextSwitches, 0, reason: '单集不触发自动下一集');
      expect(playReqs.any((q) => q['ep'] == '2'), isFalse);

      // 全屏播放器单集：不显示选集 / 上一集 / 下一集
      final ctrl = _fakeCtrl('https://cdn.test/single.m3u8');
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://cdn.test/single.m3u8',
          title: '单集视频',
          sourceName: '糖心',
          src: 'tx',
          id: '1',
          episodes: const [Episode(id: 'e1', ep: 1, title: '第 1 集')],
          controller: ctrl,
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.textContaining('选集'), findsNothing, reason: '单集不显示选集控件');
      expect(find.text('上一集'), findsNothing, reason: '单集不显示上一集');
      expect(find.text('下一集'), findsNothing, reason: '单集不显示下一集');
    }, () => _multiEpClient(playReqs, epCount: 1));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.12 ③ ≥90% 预取下一集一次（含拖动进度条）；切集重置；最后一集不触发', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final playReqs = <Map<String, String>>[];
    final created = <String, List<MhVideoController>>{};
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url, initialized: true);
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GlobalFeedPage()));
      await _settle(tester);
      playReqs.clear();
      FeedView.debugNearEndPreloads = 0;

      // 拖动进度条到 ≥90%：触发下一集预取（一次）
      final prog = find.byType(LinearProgressIndicator);
      final rect = tester.getRect(prog);
      final g = await tester.startGesture(rect.center);
      await g.moveBy(const Offset(30, 0));
      await g.moveBy(Offset(rect.width * 0.6, 0));
      await tester.pump();
      await g.up();
      await _settle(tester);
      expect(FeedView.debugNearEndPreloads, 1, reason: '拖动到 ≥90% 触发预取');
      expect(playReqs.where((q) => q['ep'] == '2').length, 1, reason: '预取下一集播放信息');

      // 进度重复 tick 不重复预取
      final ep1 = created['https://cdn.test/ep1.m3u8']!.first;
      ep1.value.position = const Duration(seconds: 96);
      ep1.notifyForTesting();
      await _settle(tester, rounds: 3);
      expect(FeedView.debugNearEndPreloads, 1, reason: '同一集只预取一次');
      expect(playReqs.where((q) => q['ep'] == '2').length, 1);

      // 切到第 2 集后重置：≥90% 可再预取第 3 集一次
      await tester.tap(find.byKey(const ValueKey('feed-episode-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('feed-episode-2')));
      await _settle(tester);
      final ep2 = created['https://cdn.test/ep2.m3u8']!.first;
      ep2.value.position = const Duration(seconds: 95);
      ep2.notifyForTesting();
      await _settle(tester, rounds: 4);
      expect(FeedView.debugNearEndPreloads, 2, reason: '切集后重置，可预取新的下一集');
      expect(playReqs.where((q) => q['ep'] == '3').length, 1);

      // 最后一集：≥90% 不触发预取
      await tester.tap(find.byKey(const ValueKey('feed-episode-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('feed-episode-3')));
      await _settle(tester);
      final ep3 = created['https://cdn.test/ep3.m3u8']!.first;
      ep3.value.position = const Duration(seconds: 95);
      ep3.notifyForTesting();
      await _settle(tester, rounds: 4);
      expect(FeedView.debugNearEndPreloads, 2, reason: '最后一集没有下一集不触发预取');
      expect(playReqs.any((q) => q['ep'] == '4'), isFalse);
    }, () => _multiEpClient(playReqs, epCount: 3));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
