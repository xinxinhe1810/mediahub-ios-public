import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/cache_cleaner.dart';
import 'package:mediahub_app/services/image_decode.dart';
import 'package:mediahub_app/services/network_probe.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_ranker.dart';
import 'package:mediahub_app/widgets/archive_status_bar.dart';

/// 构造一个已初始化（带时长/进度）的注入控制器，避免测试里真起解码内核。
MhVideoController _fakeCtrl({double durSec = 100, double posSec = 50}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = true;
  c.value.duration = Duration(milliseconds: (durSec * 1000).round());
  c.value.position = Duration(milliseconds: (posSec * 1000).round());
  c.value.size = const Size(1920, 1080);
  return c;
}

Widget _playerApp(MhVideoController ctrl, {List<Episode> eps = const [], int initialEp = 1, String src = 'tx', String id = '1', String title = '暮色列车'}) {
  return MaterialApp(
    home: PlayerPage(
      url: 'https://example.test/v.m3u8',
      title: title,
      sourceName: '青柚',
      src: src,
      id: id,
      initialEp: initialEp,
      episodes: eps,
      controller: ctrl,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
  });

  group('v4.3 播放器增强', () {
    test('解码偏好 → 首选内核：硬解强制 AVPlayer，软解强制 libmpv，自动按容器路由', () {
      // auto: m3u8 走 AVPlayer，mkv 走 libmpv
      expect(MhVideoController.prefersAvPlayerFor('https://cdn.test/a.m3u8', 'auto'), isTrue);
      expect(MhVideoController.prefersAvPlayerFor('https://cdn.test/a.mkv', 'auto'), isFalse);
      // hw: 任何容器都先试 AVPlayer 硬解
      expect(MhVideoController.prefersAvPlayerFor('https://cdn.test/a.mkv', 'hw'), isTrue);
      // sw: 任何容器都先走 libmpv 软解
      expect(MhVideoController.prefersAvPlayerFor('https://cdn.test/a.m3u8', 'sw'), isFalse);
    });

    testWidgets('手势：双击右侧 +10s、仅底部进度条区横滑快进、长按 2x；竖滑不再调亮度/音量', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ctrl = _fakeCtrl();
      await tester.pumpWidget(_playerApp(ctrl));
      await tester.pump();

      // 双击右半屏 → 快进 10 秒 HUD
      await tester.tapAt(const Offset(300, 200));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(const Offset(300, 200));
      await tester.pump();
      expect(find.text('快进 10 秒'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));

      // 双击左半屏 → 快退 10 秒 HUD
      await tester.tapAt(const Offset(60, 200));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(const Offset(60, 200));
      await tester.pump();
      expect(find.text('快退 10 秒'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));

      // 底部进度条带内横滑：出现「快进 N 秒」提示
      final sliderRect = tester.getRect(find.byType(Slider));
      await tester.timedDragFrom(
          Offset(sliderRect.center.dx - 80, sliderRect.center.dy + 40), const Offset(170, 0), const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.textContaining('快进'), findsWidgets);
      await tester.pump(const Duration(milliseconds: 1100));

      // 长按 2x 倍速：按住期间 HUD，松手恢复
      final g = await tester.startGesture(const Offset(180, 260));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('长按 2x 倍速播放中'), findsOneWidget);
      await g.up();
      await tester.pump();
      expect(find.text('1× 倍速'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 900));

      // 竖滑不再调亮度/音量（小幅竖滑不触发退出）
      await tester.timedDragFrom(const Offset(180, 180), const Offset(0, 40), const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.textContaining('亮度'), findsNothing);
      expect(find.textContaining('音量'), findsNothing);
      await tester.timedDragFrom(const Offset(180, 520), const Offset(0, 40), const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.textContaining('亮度'), findsNothing);
      expect(find.textContaining('音量'), findsNothing);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('倍速记忆：选择后落盘，新开播放器沿用持久化倍速', (tester) async {
      final ctrl = _fakeCtrl();
      await tester.pumpWidget(_playerApp(ctrl));
      await tester.pump();
      expect(find.text('1×'), findsOneWidget);
      await tester.tap(find.text('1×'));
      await tester.pump();
      expect(find.text('1.25×'), findsOneWidget);
      expect(PlaybackSettings.speed, 1.25);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getDouble('mh_player_speed'), 1.25);

      // 模拟冷启重新加载 prefs → 新播放器直接用 1.25×
      PlaybackSettings.resetForTest();
      await PlaybackSettings.load();
      expect(PlaybackSettings.speed, 1.25);
      final ctrl2 = _fakeCtrl();
      await tester.pumpWidget(_playerApp(ctrl2));
      await tester.pump();
      expect(find.text('1.25×'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('播放设置菜单：硬解/软解切换持久化', (tester) async {
      final ctrl = _fakeCtrl();
      await tester.pumpWidget(_playerApp(ctrl));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('player-menu-btn')));
      await tester.pump();
      expect(find.text('播放设置'), findsOneWidget);
      expect(find.text('解码方式'), findsOneWidget);
      expect(find.text('硬解'), findsOneWidget);
      expect(find.text('软解'), findsOneWidget);
      // 传入的共享控制器不重建内核，仅记录并持久化偏好（真实播放器会重建并降级提示）
      await tester.tap(find.byKey(const ValueKey('decode-sw')));
      await tester.pumpAndSettle();
      expect(PlaybackSettings.decode, 'sw');
      final sp = await SharedPreferences.getInstance();
      expect(sp.getString('mh_player_decode'), 'sw');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('字幕样式：字号 小/中/大 + 描边/背景开关 持久化', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ctrl = _fakeCtrl();
      await tester.pumpWidget(_playerApp(ctrl));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('player-menu-btn')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('subsize-2')));
      await tester.pump();
      expect(PlaybackSettings.subSize, 2);
      expect(PlaybackSettings.subtitleFontSize, 19);
      await tester.tap(find.byKey(const ValueKey('sub-stroke')));
      await tester.pump();
      expect(PlaybackSettings.subStroke, isFalse);
      await tester.tap(find.byKey(const ValueKey('sub-bg')));
      await tester.pump();
      expect(PlaybackSettings.subBg, isFalse);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getInt('mh_player_sub_size'), 2);
      expect(sp.getBool('mh_player_sub_stroke'), isFalse);
      expect(sp.getBool('mh_player_sub_bg'), isFalse);

      // 重新加载后样式保持
      PlaybackSettings.resetForTest();
      await PlaybackSettings.load();
      expect(PlaybackSettings.subSize, 2);
      expect(PlaybackSettings.subStroke, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('连播：播完且关闭连播时停在片尾，返回当前集与完成标记', (tester) async {
      await PlaybackSettings.setAutoNext(false);
      final ctrl = _fakeCtrl(durSec: 60, posSec: 59.9);
      Map<dynamic, dynamic>? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  result = await Navigator.of(ctx).push<Map<dynamic, dynamic>>(MaterialPageRoute(
                    builder: (_) => PlayerPage(
                      url: 'https://example.test/v.m3u8',
                      title: '暮色列车',
                      sourceName: '青柚',
                      src: 'tx',
                      id: '1',
                      initialEp: 1,
                      episodes: const [Episode(id: 'a', ep: 1, title: '第 1 集'), Episode(id: 'b', ep: 2, title: '第 2 集')],
                      controller: ctrl,
                    ),
                  ));
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('选集 1/2'), findsOneWidget);
      // 模拟播放结束
      ctrl.value.completed = true;
      ctrl.notifyForTesting();
      await tester.pump();
      expect(find.text('选集 1/2'), findsOneWidget, reason: '关闭连播时播完不自动切集');

      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();
      expect(result?['ep'], 1);
      expect(result?['completed'], true);
      expect(result?['advanced'], false);
      expect(PlaybackSettings.autoNext, isFalse);
    });

    test('连播下一集判定：播放器与详情页一致，末集返回 null', () {
      const eps = [
        Episode(id: 'a', ep: 1, title: ''),
        Episode(id: 'b', ep: 2, title: ''),
        Episode(id: 'c', ep: 3, title: ''),
      ];
      expect(PlayerPage.nextEpisodeFor(eps, 1), 2);
      expect(PlayerPage.nextEpisodeFor(eps, 3), isNull);
      expect(DetailPage.nextEpAfter(eps, 2), 3);
      expect(DetailPage.nextEpAfter(eps, 3), isNull);
      // 非连续集号按列表顺序推进
      const gaps = [Episode(id: 'a', ep: 1, title: ''), Episode(id: 'c', ep: 5, title: '')];
      expect(PlayerPage.nextEpisodeFor(gaps, 1), 5);
      expect(DetailPage.nextEpAfter(gaps, 5), isNull);
    });

    test('播放设置持久化：音量/连播/解码/倍速落盘并回读', () async {
      await PlaybackSettings.setVolume(0.4);
      await PlaybackSettings.setAutoNext(false);
      await PlaybackSettings.setDecode('hw');
      await PlaybackSettings.setSpeed(1.5);
      PlaybackSettings.resetForTest();
      await PlaybackSettings.load();
      expect(PlaybackSettings.volume, 0.4);
      expect(PlaybackSettings.autoNext, isFalse);
      expect(PlaybackSettings.decode, 'hw');
      expect(PlaybackSettings.speed, 1.5);
    });
  });

  group('v4.3 详情页归档重试', () {
    testWidgets('ArchiveStatusBar partial 只重试缺项并回填已提交数量', (tester) async {
      var hits = 0;
      String? path;
      Map<String, dynamic>? body;
      final client = MockClient((req) async {
        hits++;
        path = req.url.path;
        try {
          body = (jsonDecode(req.body) as Map).cast<String, dynamic>();
        } catch (_) {}
        return http.Response.bytes(utf8.encode(jsonEncode({'acceptedParts': ['poster', 'nfo']})), 200,
            headers: {'content-type': 'application/json'});
      });

      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: ArchiveStatusBar(
            archive: {
              'archiveId': 'a1',
              'state': 'partial',
              'verified': 2,
              'required': 4,
              'missing': ['poster', 'nfo'],
            },
          ),
        ),
      ));
      await tester.pump();
      expect(find.textContaining('部分保存 · 已校验 2/4'), findsOneWidget);
      // ArchiveStatusBar 走 package:http 顶层 post；用 runWithClient 注入 MockClient 拦截（不触真实网络）
      await http.runWithClient(() async {
        await tester.tap(find.text('只重试缺项 ›'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }, () => client);
      await tester.pump();
      expect(hits, 1);
      expect(path, '/v4/archives/a1/retry');
      expect(body?['parts'], ['poster', 'nfo']);
      expect(find.text('已提交补齐 2 个缺项'), findsOneWidget);
    });
  });

  group('v4.3 图片解码 / 网络探测 / 缓存清理', () {
    test('列表图片降分辨率：按布局宽 × DPR 计算并夹在上下限', () {
      expect(ImageDecode.targetCacheWidth(logicalWidth: 180, dpr: 3), 540);
      expect(ImageDecode.targetCacheWidth(logicalWidth: 400, dpr: 3), ImageDecode.defaultMaxPx);
      expect(ImageDecode.targetCacheWidth(logicalWidth: 10, dpr: 1), ImageDecode.defaultMinPx);
      expect(ImageDecode.targetCacheWidth(logicalWidth: 0), ImageDecode.defaultMinPx);
      expect(ImageDecode.targetCacheWidth(logicalWidth: 200, dpr: 0), 200);
      expect(ImageDecode.cacheWidthForCard(182, dpr: 2), 360);
    });

    test('网络探测新鲜度驱动 RouteRanker：LAN 探测结束后优先本地，外网探测优先端侧', () async {
      RouteRanker.instance.reset();
      RouteRanker.instance.clearProbe();
      addTearDown(() => RouteRanker.instance.clearProbe());

      final lan = RouteRanker.instance.rank(src: 'tx', baseUrl: 'http://192.168.5.10:8890', hasNasCache: true);
      expect(lan.first, MediaLoadPath.local, reason: '无新鲜探测时按内网地址判定 LAN');

      RouteRanker.instance.applyProbe(scope: NetworkScope.tailscale, rttMs: 42);
      expect(RouteRanker.instance.hasFreshProbe, isTrue);
      final wan = RouteRanker.instance.rank(src: 'tx', baseUrl: 'http://192.168.5.10:8890', hasNasCache: true);
      expect(wan.first, MediaLoadPath.client, reason: '新鲜探测为外网时，在线源优先端侧，避免占家宽上行');
      expect(wan.indexOf(MediaLoadPath.local), greaterThan(0));
      RouteRanker.instance.clearProbe();
      final again = RouteRanker.instance.rank(src: 'tx', baseUrl: 'http://192.168.5.10:8890', hasNasCache: true);
      expect(again.first, MediaLoadPath.local, reason: '探测过期/清除后回到实时判定');
    });

    test('NetworkProbe.run 成功后写入 RouteRanker 新鲜度与 RTT', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.write('ok');
        await req.response.close();
      });
      RouteRanker.instance.reset();
      RouteRanker.instance.clearProbe();
      NetworkProbe.resetForTest();
      addTearDown(() async {
        RouteRanker.instance.clearProbe();
        NetworkProbe.resetForTest();
        await server.close(force: true);
      });
      final scope = await NetworkProbe.run(baseUrl: 'http://127.0.0.1:${server.port}');
      expect(scope, NetworkScope.lan);
      expect(NetworkProbe.probedAt, isNotNull);
      expect(RouteRanker.instance.hasFreshProbe, isTrue);
      expect(RouteRanker.instance.probedScope, NetworkScope.lan);
    });

    test('缓存清理只删 App 内缓存并统计释放大小', () async {
      final tmp = await Directory.systemTemp.createTemp('mh_cache_img_');
      final cache = await Directory.systemTemp.createTemp('mh_cache_vid_');
      File('${tmp.path}/a.jpg').writeAsBytesSync(List.filled(2048, 1));
      Directory('${tmp.path}/sub').createSync();
      File('${tmp.path}/sub/b.jpg').writeAsBytesSync(List.filled(1024, 2));
      Directory('${cache.path}/hls').createSync(recursive: true);
      File('${cache.path}/hls/seg.ts').writeAsBytesSync(List.filled(4096, 3));
      CacheCleaner.tempDirOverride = tmp.path;
      CacheCleaner.appCacheDirOverride = cache.path;
      addTearDown(() {
        CacheCleaner.tempDirOverride = null;
        CacheCleaner.appCacheDirOverride = null;
        try { tmp.deleteSync(recursive: true); } catch (_) {}
        try { cache.deleteSync(recursive: true); } catch (_) {}
      });
      final freed = await CacheCleaner.clearAll();
      expect(freed, 2048 + 1024 + 4096);
      expect(tmp.listSync(), isEmpty);
      expect(Directory('${cache.path}/hls').listSync(), isEmpty);
      expect(CacheCleaner.formatBytes(4096), '4.0 KB');
      expect(CacheCleaner.formatBytes(0), '0 B');
    });
  });
}
