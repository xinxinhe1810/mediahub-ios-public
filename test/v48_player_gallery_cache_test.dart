import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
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

const String _diskKey = 'mh_playinfo_disk_v1';

MhVideoController _fakeCtrl({double durSec = 100, double posSec = 0, bool playing = true}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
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

http.Response _playInfoResp(String url, {String route = 'direct'}) => _json({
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

  group('v4.8 图集多视频变集', () {
    test('media 多条 kind=video → eps 1..N，标题用媒体名/序号，epid/cover 保留', () {
      final d = MediaDetail.fromJson({
        'id': 'g1',
        'title': '图集',
        'cover': '/api/cover.jpg',
        'playable': true,
        'eps': const [],
        'media': [
          {'kind': 'image', 'url': 'https://cdn.test/1.jpg'},
          {'kind': 'video', 'url': 'https://embed.test/a', 'epid': 'vid-a', 'title': '视频A', 'cover': 'https://cdn.test/a.jpg'},
          {'kind': 'video', 'url': 'https://embed.test/b', 'epid': 'vid-b', 'title': '', 'cover': 'https://cdn.test/b.jpg'},
          {'kind': 'video', 'url': 'https://embed.test/c', 'epid': 'vid-c', 'title': '视频C'},
        ],
      });
      expect(d.eps.length, 3);
      expect(d.eps.map((e) => e.ep).toList(), [1, 2, 3]);
      expect(d.eps[0].title, '视频A');
      expect(d.eps[1].title, '视频 2', reason: '无标题时用序号兜底');
      expect(d.eps[2].title, '视频C');
      expect(d.eps[0].epid, 'vid-a');
      expect(d.eps[1].cover, 'https://cdn.test/b.jpg');
      expect(d.eps[1].playEpid(pageId: 'g1'), 'vid-b');
    });

    testWidgets('详情页展示多视频集数，点第 2 集带同一解析路径进播放器', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final requested = <Map<String, String>>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': 'g1',
            'title': '多视频图集',
            'cover': 'https://cdn.test/page-cover.jpg',
            'playable': true,
            'eps': const [],
            'media': [
              {'kind': 'video', 'url': 'https://embed.test/a', 'epid': 'vid-a', 'title': '视频A'},
              {'kind': 'video', 'url': 'https://embed.test/b', 'epid': 'vid-b', 'title': '视频B'},
            ],
          });
        }
        if (p == '/api/s/m3u8') {
          requested.add(Map<String, String>.from(req.url.queryParameters));
          return _playInfoResp('https://cdn.test/${req.url.queryParameters['ep']}.m3u8');
        }
        return _json({});
      });
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      DetailPage.debugWarmHook = (_) async {};
      final cpt = sources.firstWhere((s) => s.key == 'cpt');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: cpt,
            item: const MediaItem(id: 'g1', title: '多视频图集', cover: '', src: 'cpt', type: 'image'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('共 2 集'), findsOneWidget);
        expect(find.text('视频A'), findsOneWidget);
        expect(find.text('视频B'), findsOneWidget);

        await tester.tap(find.text('视频B'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 300));
        final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
        expect(page.initialEp, 2);
        expect(page.episodes.length, 2);
        expect(page.cover, 'https://cdn.test/page-cover.jpg', reason: '页面封面传入播放器兜底');
        expect(requested.any((q) => q['ep'] == '2' && q['epid'] == 'vid-b'), isTrue,
            reason: '详情点第 2 集与播放器切集走同一 epid 规则');
        expect(requested.any((q) => q['ep'] == '2' && q['epid'] == 'g1'), isFalse,
            reason: '不能把页面 id 当 epid');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v4.8 放大态切集与详情同一解析路径', () {
    testWidgets('cpt 图集视频：切集用单集 epid（uuid）而非页面 id，切换成功', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final requested = <Map<String, String>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          requested.add(Map<String, String>.from(req.url.queryParameters));
          return _playInfoResp('https://cdn.test/${req.url.queryParameters['ep']}.m3u8');
        }
        return _json({});
      });
      final ep1 = _fakeCtrl();
      final ep2 = _fakeCtrl(posSec: 0);
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) async {};
      const eps = [
        Episode(id: 'slug', ep: 1, title: '视频1', epid: 'uuid-1'),
        Episode(id: 'slug', ep: 2, title: '视频2', epid: 'uuid-2'),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '图集视频',
            sourceName: '测试源',
            src: 'cpt',
            id: 'slug',
            episodes: eps,
            controller: ep1,
          ),
        ));
        await tester.pump();
        await tester.tap(find.text('下一集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('选集 2/2'), findsOneWidget);
        expect(find.textContaining('切换失败'), findsNothing);
        expect(requested.any((q) => q['ep'] == '2' && q['epid'] == 'uuid-2'), isTrue);
        expect(requested.any((q) => q['epid'] == 'slug'), isFalse, reason: '不能把页面 id 当 epid 传');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('cos ep id 为 URL：切集把 URL 当 epid 传递且不失败', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final requested = <Map<String, String>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          requested.add(Map<String, String>.from(req.url.queryParameters));
          return _playInfoResp('https://cdn.test/${req.url.queryParameters['ep']}.m3u8');
        }
        return _json({});
      });
      const url2 = 'https://media.example.test/album/2/playlist.m3u8';
      final ep1 = _fakeCtrl();
      final ep2 = _fakeCtrl(posSec: 0);
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) async {};
      final eps = [
        const Episode(id: 'https://media.example.test/album/1/playlist.m3u8', ep: 1, title: '第1段'),
        const Episode(id: url2, ep: 2, title: '第2段'),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: 'cos',
            sourceName: '测试源',
            src: 'cos',
            id: 'album-1',
            episodes: eps,
            controller: ep1,
          ),
        ));
        await tester.pump();
        await tester.tap(find.text('下一集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('选集 2/2'), findsOneWidget);
        expect(requested.any((q) => q['ep'] == '2' && q['epid'] == url2), isTrue);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v4.8 播放器加载态封面兜底', () {
    Finder coverImage(String url) => find.byWidgetPredicate((w) {
          if (w is! Image) return false;
          final p = w.image;
          return p is NetworkImage && p.url == url;
        });

    testWidgets('首次解析/缓冲显示模糊封面 + 小转圈，起播后隐藏', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final gate = Completer<void>();
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          await gate.future;
          return _playInfoResp('https://cdn.test/ready.m3u8');
        }
        return _json({});
      });
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      const cover = 'https://cdn.test/page-cover.jpg';
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: PlayerPage(
            url: '',
            title: '封面兜底',
            sourceName: '测试源',
            src: 'cpt',
            id: 'slug',
            cover: cover,
            episodes: [Episode(id: 'slug', ep: 1, title: '视频1')],
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.byKey(const ValueKey('player-resolving')), findsOneWidget);
        expect(coverImage(MediaHubApi.coverUrl('cpt', const {'cover': cover, 'id': 'slug'})), findsOneWidget);
        expect(find.byType(CupertinoActivityIndicator), findsWidgets);

        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('player-resolving')), findsNothing);
        expect(coverImage(MediaHubApi.coverUrl('cpt', const {'cover': cover, 'id': 'slug'})), findsNothing, reason: '起播后隐藏封面兜底');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('切集加载态用目标集封面（无则页面封面）', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final gate = Completer<void>();
      final ep1 = _fakeCtrl();
      final ep2 = _fakeCtrl(posSec: 0);
      PlayerPage.debugControllerFactory = (_, __, ___) => ep2;
      PlayerPage.debugInitializeHook = (_) => gate.future;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          return _playInfoResp('https://cdn.test/2.m3u8');
        }
        return _json({});
      });
      const pageCover = 'https://cdn.test/page-cover.jpg';
      const ep2Cover = 'https://cdn.test/ep2-cover.jpg';
      const eps = [
        Episode(id: 'a', ep: 1, title: '第1集'),
        Episode(id: 'b', ep: 2, title: '第2集', cover: ep2Cover),
      ];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: PlayerPage(
            url: 'https://example.test/v.m3u8',
            title: '切集封面',
            sourceName: '测试源',
            src: 'cpt',
            id: '1',
            cover: pageCover,
            episodes: eps,
            controller: ep1,
          ),
        ));
        await tester.pump();
        await tester.tap(find.text('下一集'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(find.byKey(const ValueKey('player-ep-loading')), findsOneWidget);
        expect(coverImage(MediaHubApi.coverUrl('cpt', const {'cover': ep2Cover, 'id': '1'})), findsOneWidget);
        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('player-ep-loading')), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('v4.8 playInfo 磁盘缓存', () {
    test('跨实例/重启命中磁盘秒开并后台刷新，TTL 覆盖 2 分钟以上', () async {
      var hits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          hits++;
          return _playInfoResp('https://cdn.test/v$hits.m3u8', route: 'direct');
        }
        return _json({});
      });
      await http.runWithClient(() async {
        final a = await MediaHubApi.instance.playInfo('tx', '9', ep: 1);
        expect(a.url, 'https://cdn.test/v1.m3u8');
        // 等落盘完成并校验持久化内容
        await MediaHubPlayInfoApi.flushPendingWrites();
        final sp = await SharedPreferences.getInstance();
        final raw = sp.getString(_diskKey);
        expect(raw, isNotNull, reason: 'playInfo 必须写入磁盘缓存');
        final map = jsonDecode(raw!) as Map;
        final entry = map.values.first as Map;
        final exp = entry['exp'] as int;
        final now = DateTime.now().millisecondsSinceEpoch;
        expect(exp - now, greaterThan(2 * 60 * 1000), reason: '磁盘 TTL 要大于 2 分钟');

        // 模拟 App 重启：清空内存与 _disk，仅保留 SharedPreferences，再按启动流程读盘
        MediaHubPlayInfoApi.clearMemoryCache();
        await MediaHubPlayInfoApi.ensureLoaded();
        final b = await MediaHubApi.instance.playInfo('tx', '9', ep: 1);
        expect(b.url, 'https://cdn.test/v1.m3u8', reason: '命中磁盘秒开旧地址');
        // 后台刷新在命中后静默进行
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(hits, greaterThanOrEqualTo(2), reason: '命中磁盘后后台刷新');
        final c = await MediaHubApi.instance.playInfo('tx', '9', ep: 1);
        expect(c.url, 'https://cdn.test/v2.m3u8', reason: '刷新后的新地址写回缓存');
      }, () => client);
    });

    test('dy 使用短磁盘 TTL；过期的磁盘项会重新解析', () async {
      var hits = 0;
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/m3u8') {
          hits++;
          return _playInfoResp('https://cdn.test/dy$hits.m3u8', route: 'direct');
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await MediaHubApi.instance.playInfo('dy', 'd1', ep: 1);
        await MediaHubPlayInfoApi.flushPendingWrites();
        final sp = await SharedPreferences.getInstance();
        final map = jsonDecode(sp.getString(_diskKey)!) as Map;
        final entry = map.values.first as Map;
        final exp = entry['exp'] as int;
        final now = DateTime.now().millisecondsSinceEpoch;
        expect(exp - now, lessThanOrEqualTo(MediaHubPlayInfoApi.dyDiskTtlMs + 2000));
        expect(exp - now, lessThan(MediaHubPlayInfoApi.diskTtlMs));

        // 强制把磁盘项改成已过期，重启后应回源
        entry['exp'] = now - 1000;
        MediaHubPlayInfoApi.clearMemoryCache();
        await SharedPreferences.getInstance();
        await sp.setString(_diskKey, jsonEncode(map));
        await MediaHubPlayInfoApi.ensureLoaded();
        final b = await MediaHubApi.instance.playInfo('dy', 'd1', ep: 1);
        expect(b.url, 'https://cdn.test/dy2.m3u8');
      }, () => client);
      expect(hits, 2);
    });
  });
}
