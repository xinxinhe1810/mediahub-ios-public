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

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

MhVideoController _fakeCtrl(String url) {
  final c = MhVideoController.networkUrl(Uri.parse(url));
  c.value.isInitialized = true;
  c.value.isPlaying = false;
  c.value.duration = const Duration(seconds: 100);
  c.value.position = const Duration(seconds: 10);
  c.value.size = const Size(1280, 720);
  return c;
}

MockClient _feedClient() {
  return MockClient((req) async {
    final p = req.url.path;
    if (p == '/api/s/detail') {
      final id = req.url.queryParameters['id'] ?? '';
      return _json({'id': id, 'title': '视频$id', 'playable': true});
    }
    if (p == '/api/s/m3u8') {
      final id = req.url.queryParameters['id'] ?? '';
      return _json({
        'url': 'https://cdn.test/$id.m3u8',
        'route': 'direct',
        'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
      });
    }
    if (p == '/api/taste/bans') return _json(const []);
    return _json({});
  });
}

Future<void> _settle(WidgetTester tester, {int rounds = 12}) async {
  await tester.pump();
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _setPhone(WidgetTester tester) async {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _feed(List<MediaItem> items, {Key? key}) => MaterialApp(
      home: Scaffold(
        body: FeedView(key: key, items: items),
      ),
    );

Widget _player(MhVideoController c) => MaterialApp(
      home: PlayerPage(
        url: 'https://cdn.test/a.m3u8',
        title: '静音测试',
        sourceName: '测试源',
        controller: c,
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    Privacy.enabled.value = false;
    FeedView.debugControllerFactory = null;
    FeedView.debugInitializeHook = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
    FeedView.clearEpisodeMemoryForTest();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDown(() {
    FeedView.debugControllerFactory = null;
    FeedView.debugInitializeHook = null;
    FeedView.debugPreloadAlive = 0;
    FeedView.debugPreloadPeak = 0;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    Privacy.enabled.value = false;
  });

  testWidgets('v5.13 ① FeedView 切换静音：全局持久化更新，重建后仍为新状态', (tester) async {
    await _setPhone(tester);
    final created = <MhVideoController>[];
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url);
      created.add(c);
      return c;
    };
    const items = [
      MediaItem(id: '1', title: '视频1', cover: '', src: 'tx', type: 'video'),
    ];

    await http.runWithClient(() async {
      await tester.pumpWidget(_feed(items));
      await _settle(tester);

      // 首次默认静音
      expect(PlaybackSettings.muted, isTrue);
      expect(created, isNotEmpty);
      expect(created.last.muted, isTrue, reason: '默认静音');
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);

      // 点静音开关 → 全局有声 + 持久化 + 控制器同步
      await tester.tap(find.byIcon(Icons.volume_off_rounded));
      await _settle(tester);
      expect(PlaybackSettings.muted, isFalse, reason: '切换写入全局状态');
      expect(PlaybackSettings.mutedNotifier.value, isFalse, reason: '可监听状态同步');
      final sp = await SharedPreferences.getInstance();
      expect(sp.getBool('mh_player_muted'), isFalse, reason: '写入 SharedPreferences');
      expect(created.last.muted, isFalse, reason: '当前控制器同步有声');
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      expect(find.byIcon(Icons.volume_off_rounded), findsNothing);

      // 重建 FeedView（新 State）：沿用全局状态，不再回到静音
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      created.clear();
      await tester.pumpWidget(_feed(items, key: const ValueKey('feed-rebuilt')));
      await _settle(tester);
      expect(created, isNotEmpty);
      expect(created.last.muted, isFalse, reason: '新建控制器使用全局有声状态');
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      expect(find.byIcon(Icons.volume_off_rounded), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }, _feedClient);
  });

  testWidgets('v5.13 ② 预加载/新建控制器使用全局静音状态，并随全局切换同步', (tester) async {
    await _setPhone(tester);
    // 全局已有声（上次用户切换后的状态）
    await PlaybackSettings.setMuted(false);
    final created = <String, List<MhVideoController>>{};
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url);
      created.putIfAbsent(url, () => []).add(c);
      return c;
    };
    const items = [
      MediaItem(id: '1', title: '视频1', cover: '', src: 'tx', type: 'video'),
      MediaItem(id: '2', title: '视频2', cover: '', src: 'tx', type: 'video'),
    ];

    await http.runWithClient(() async {
      await tester.pumpWidget(_feed(items));
      await _settle(tester, rounds: 20);

      final cur = created['https://cdn.test/1.m3u8']?.first;
      final pre = created['https://cdn.test/2.m3u8']?.first;
      expect(cur, isNotNull, reason: '当前条目控制器已创建');
      expect(pre, isNotNull, reason: '下一条预加载控制器已创建');
      expect(cur!.muted, isFalse, reason: '新建当前控制器不得硬编码静音');
      expect(pre!.muted, isFalse, reason: '预加载控制器不得硬编码静音');
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);

      // 在 FeedView 点静音 → 预加载控制器也同步静音
      await tester.tap(find.byIcon(Icons.volume_up_rounded));
      await _settle(tester);
      expect(PlaybackSettings.muted, isTrue);
      expect(cur.muted, isTrue, reason: '当前控制器同步静音');
      expect(pre.muted, isTrue, reason: '预加载控制器同步静音');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }, _feedClient);
  });

  testWidgets('v5.13 ③ PlayerPage 初始静音取自全局，点击写回并同步正在播放页', (tester) async {
    await _setPhone(tester);

    // 全局有声：PlayerPage 初始不再强制静音
    await PlaybackSettings.setMuted(false);
    final c1 = _fakeCtrl('https://cdn.test/a.m3u8');
    c1.value.isPlaying = true;

    await tester.pumpWidget(_player(c1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget, reason: '全局有声时图标为有声');
    expect(find.byIcon(Icons.volume_off_rounded), findsNothing);
    expect(c1.muted, isFalse, reason: '控制器对齐全局静音状态');
    expect(PlaybackSettings.muted, isFalse);

    // 点静音开关 → 写回全局 + 持久化 + 控制器同步
    await tester.tap(find.byIcon(Icons.volume_up_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(PlaybackSettings.muted, isTrue, reason: '点击切换写回全局');
    expect(PlaybackSettings.mutedNotifier.value, isTrue);
    final sp = await SharedPreferences.getInstance();
    expect(sp.getBool('mh_player_muted'), isTrue, reason: '持久化静音');
    expect(c1.muted, isTrue, reason: '控制器同步静音');
    expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);

    // 其它页面（如 FeedView）切换静音：正在播的 PlayerPage 跟随
    await PlaybackSettings.setMuted(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(c1.muted, isFalse, reason: '监听 notifier 同步到正在播放的控制器');
    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));

    // 再次进入 PlayerPage：初始状态沿用全局（有声）
    final c2 = _fakeCtrl('https://cdn.test/a.m3u8');
    await tester.pumpWidget(_player(c2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(c2.muted, isFalse, reason: '重进 PlayerPage 保持全局有声');
    expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('v5.13 ④ 模拟重启（reset + load）：静音状态从持久化恢复并生效', (tester) async {
    await _setPhone(tester);
    SharedPreferences.setMockInitialValues({'mh_player_muted': false});
    PlaybackSettings.resetForTest();

    // 模拟冷启：main() 里 load 读取持久化
    expect(PlaybackSettings.muted, isTrue, reason: '未 load 前静态默认静音');
    await PlaybackSettings.load();
    expect(PlaybackSettings.muted, isFalse, reason: 'load 读取持久化的有声状态');
    expect(PlaybackSettings.mutedNotifier.value, isFalse);

    final created = <MhVideoController>[];
    FeedView.debugControllerFactory = (url, _) {
      final c = _fakeCtrl(url);
      created.add(c);
      return c;
    };
    const items = [
      MediaItem(id: '1', title: '视频1', cover: '', src: 'tx', type: 'video'),
    ];
    await http.runWithClient(() async {
      await tester.pumpWidget(_feed(items));
      await _settle(tester);
      expect(created, isNotEmpty);
      expect(created.last.muted, isFalse, reason: '重启后 FeedView 首帧即有声');
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);

      // 切回静音并落盘后再次模拟重启
      await tester.tap(find.byIcon(Icons.volume_up_rounded));
      await _settle(tester);
      expect(PlaybackSettings.muted, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));

      PlaybackSettings.resetForTest();
      await PlaybackSettings.load();
      expect(PlaybackSettings.muted, isTrue, reason: '重启后保持静音');

      final c = _fakeCtrl('https://cdn.test/a.m3u8');
      await tester.pumpWidget(_player(c));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
      expect(c.muted, isTrue);
    }, _feedClient);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
