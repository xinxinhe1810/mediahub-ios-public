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
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/widgets/feed_view.dart';

MhVideoController _fakeCtrl({bool playing = true, Size size = const Size(720, 1280)}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 5);
  c.value.size = size;
  return c;
}

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

MockClient _feedClient({bool fail = false}) {
  return MockClient((req) async {
    final p = req.url.path;
    if (fail) return _json({'error': 'boom'}, 500);
    if (p == '/api/s/detail') {
      return _json({'id': '1', 'title': '竖屏视频', 'playable': true});
    }
    if (p == '/api/s/m3u8') {
      return _json({
        'url': 'https://cdn.test/direct.m3u8',
        'route': 'direct',
        'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
      });
    }
    return _json({});
  });
}

http.Response _playInfoResp(String route, String url) => _json({
      'url': url,
      'route': route,
      'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
    });

MockClient _playClient() {
  return MockClient((req) async {
    if (req.url.path == '/api/s/m3u8') {
      return _playInfoResp('direct', 'https://cdn.test/direct.m3u8');
    }
    return _json({});
  });
}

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
    FeedView.debugControllerFactory = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugNearEndPreloads = 0;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
    Privacy.enabled.value = false;
  });

  tearDown(() {
    Privacy.enabled.value = false;
    FeedView.debugControllerFactory = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugNearEndPreloads = 0;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
  });

  group('v5.9 推荐流视频 contain + 封面虚化背景', () {
    testWidgets('播放就绪：视频 contain 居中不裁切，留白为封面高斯虚化背景', (tester) async {
      _setPhone(tester);
      FeedView.debugControllerFactory = (_, __) => _fakeCtrl();
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: FeedView(
              items: const [
                MediaItem(id: '1', title: '竖屏视频', cover: 'https://cdn.test/cover.jpg', src: 'tx', type: 'video'),
              ],
            ),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 120));

        final fit = find.byKey(const ValueKey('feed-video-contain'));
        expect(fit, findsOneWidget, reason: '视频就绪后按原始比例完整展示');
        final box = tester.widget<FittedBox>(fit);
        expect(box.fit, BoxFit.contain, reason: '必须 contain 而非 cover 裁切');

        final bg = find.byKey(const ValueKey('feed-video-bg'));
        expect(bg, findsOneWidget, reason: '留白区域用当前条目封面做虚化背景');
        expect(tester.widget(bg), isA<ImageFiltered>());
        // 背景是封面（RouteImage 链路上有 Image），不是纯黑底
        expect(find.descendant(of: bg, matching: find.byType(Image)), findsWidgets);
        // 虚化幅度适中，可看出封面轮廓
        expect(FeedView.bgBlurSigma, inInclusiveRange(10, 16));
        // 未就绪封面虚化更小 → 更清晰
        expect(FeedView.idleCoverBlurSigma, lessThan(FeedView.bgBlurSigma));
      }, () => _feedClient());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('未就绪：仍是全屏 cover 封面，虚化幅度比播放态背景更小', (tester) async {
      _setPhone(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: FeedView(
              items: const [
                MediaItem(id: '1', title: '加载中', cover: 'https://cdn.test/cover.jpg', src: 'tx', type: 'video'),
              ],
            ),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 120));

        expect(find.byKey(const ValueKey('feed-video-contain')), findsNothing);
        final idle = find.byKey(const ValueKey('feed-idle-bg'));
        expect(idle, findsOneWidget, reason: '未就绪时展示全屏封面');
        expect(tester.widget(idle), isA<ImageFiltered>());
        expect(find.descendant(of: idle, matching: find.byType(Image)), findsWidgets);
        expect(FeedView.idleCoverBlurSigma, lessThanOrEqualTo(4), reason: '首次加载封面保持清晰');
        expect(FeedView.idleCoverBlurSigma, lessThan(FeedView.bgBlurSigma));
      }, () => _feedClient(fail: true));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.9 切集局部 loading（不遮挡当前播放）', () {
    testWidgets('切集时出现局部小胶囊提示、当前集继续播放，切完清除', (tester) async {
      _setPhone(tester);
      final ep1 = _fakeCtrl(size: const Size(1280, 720));
      final ep2 = _fakeCtrl(size: const Size(1280, 720));
      final gate = Completer<void>();
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) => gate.future;
      final client = _playClient();
      const eps = [Episode(id: 'a', ep: 1, title: '第 1 集'), Episode(id: 'b', ep: 2, title: '第 2 集')];
      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('tx', '1', ep: 2, epid: 'b');
      }, () => client);

      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '切集',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          episodes: eps,
          controller: ep1,
        ),
      ));
      await tester.pump();
      expect(find.text('选集 1/2'), findsOneWidget);

      await tester.tap(find.text('下一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      final pill = find.byKey(const ValueKey('player-ep-loading'));
      expect(pill, findsOneWidget, reason: '有局部 loading 提示');
      expect(find.textContaining('正在加载第 2 集'), findsOneWidget);
      // 局部提示：不是全屏遮罩（尺寸远小于屏幕，不覆盖整页）
      final size = tester.getSize(pill);
      expect(size.width, lessThan(320));
      expect(size.height, lessThan(80));
      final screen = tester.getSize(find.byType(Scaffold).first);
      expect(size.height, lessThan(screen.height * 0.2));
      // 当前集仍在播放，未中断
      expect(ep1.value.isPlaying, isTrue, reason: '新集就绪前当前视频继续播放');
      expect(find.text('选集 1/2'), findsOneWidget, reason: '旧集保留到新集 ready');

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('player-ep-loading')), findsNothing, reason: '切集完成清除提示');
      expect(find.text('选集 2/2'), findsOneWidget);
      expect(ep2.value.isPlaying, isTrue);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('首次进入播放器（尚无内容）仍可用整页加载态', (tester) async {
      _setPhone(tester);
      final gate = Completer<void>();
      final ctrl = _fakeCtrl();
      PlayerPage.debugControllerFactory = (_, __, ___) => ctrl;
      PlayerPage.debugInitializeHook = (_) => gate.future;
      final client = _playClient();
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: '',
            title: '首发',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(find.byKey(const ValueKey('player-resolving')), findsOneWidget);
        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('player-resolving')), findsNothing);
      }, () => client);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('切集失败恢复上一集并轻提示，不卡死', (tester) async {
      _setPhone(tester);
      final ep1 = _fakeCtrl(size: const Size(1280, 720));
      final ep2 = _fakeCtrl(size: const Size(1280, 720));
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) async => throw StateError('ep2 init failed');
      final client = _playClient();
      const eps = [Episode(id: 'a', ep: 1, title: '第 1 集'), Episode(id: 'b', ep: 2, title: '第 2 集')];
      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('tx', '1', ep: 2, epid: 'b');
      }, () => client);

      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '切集失败',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
          episodes: eps,
          controller: ep1,
        ),
      ));
      await tester.pump();
      await tester.tap(find.text('下一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('player-ep-loading')), findsNothing, reason: '失败后清除切集提示');
      expect(find.text('选集 1/2'), findsOneWidget);
      expect(find.textContaining('切换失败'), findsOneWidget);
      expect(find.textContaining('已恢复第 1 集'), findsOneWidget);
      expect(ep1.value.isPlaying, isTrue, reason: '失败后恢复上一集且可重试');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v5.9 进度 ≥90% 预加载下一集', () {
    testWidgets('进度到 90% 触发下一集预取一次且不重复，当前集继续播放不切换', (tester) async {
      _setPhone(tester);
      var playInfoCalls = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          playInfoCalls++;
          final ep = req.url.queryParameters['ep'] ?? '';
          return _playInfoResp('direct', 'https://cdn.test/$ep.m3u8');
        }
        return _json({});
      });
      final ep1 = _fakeCtrl(size: const Size(1280, 720));
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl(size: const Size(1280, 720));
      const eps = [
        Episode(id: 'a', ep: 1, title: '第 1 集'),
        Episode(id: 'b', ep: 2, title: '第 2 集'),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '预加载下一集',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            episodes: eps,
            controller: ep1,
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        // 忽略起播阶段已有的下一集 playInfo 预取，重新计次
        MediaHubPlayInfoApi.clearCache();
        playInfoCalls = 0;
        PlayerPage.debugNearEndPreloads = 0;

        ep1.value.position = const Duration(seconds: 95);
        ep1.notifyForTesting();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(PlayerPage.debugNearEndPreloads, 1, reason: '≥90% 触发一次下一集预加载');
        expect(playInfoCalls, greaterThanOrEqualTo(1), reason: '请求下一集播放信息/地址并缓存');

        // 再次 tick 不重复触发
        ep1.value.position = const Duration(seconds: 97);
        ep1.notifyForTesting();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(PlayerPage.debugNearEndPreloads, 1, reason: '同一集只触发一次');
        expect(playInfoCalls, 1, reason: '不重复请求');
        // 不自动切换、不打断当前播放
        expect(find.text('选集 1/2'), findsOneWidget);
        expect(ep1.value.isPlaying, isTrue);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('拖动进度条到 ≥90% 也触发（一次性）；最后一集不触发', (tester) async {
      _setPhone(tester);
      final client = _playClient();
      final ep1 = _fakeCtrl(size: const Size(1280, 720));
      final ep2 = _fakeCtrl(size: const Size(1280, 720));
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) async {};
      const eps = [
        Episode(id: 'a', ep: 1, title: '第 1 集'),
        Episode(id: 'b', ep: 2, title: '第 2 集'),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '拖动触发',
            sourceName: '测试源',
            src: 'tx',
            id: '1',
            episodes: eps,
            controller: ep1,
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        MediaHubPlayInfoApi.clearCache();
        PlayerPage.debugNearEndPreloads = 0;

        final slider = tester.widget<Slider>(find.byType(Slider));
        slider.onChangeEnd!(95000);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(PlayerPage.debugNearEndPreloads, 1, reason: '拖动到 ≥90% 触发');
        slider.onChangeEnd!(92000);
        await tester.pump();
        expect(PlayerPage.debugNearEndPreloads, 1, reason: '仍同一集不重复');

        // 切到最后一集后 90% 不触发
        await tester.tap(find.text('下一集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 100));
        final ctrl2 = ep2;
        ctrl2.value.duration = const Duration(seconds: 100);
        ctrl2.value.position = const Duration(seconds: 95);
        ctrl2.notifyForTesting();
        await tester.pump();
        expect(PlayerPage.debugNearEndPreloads, 1, reason: '最后一集没有下一集不触发预加载');
        expect(find.text('选集 2/2'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
    });
  });
}
