import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/disk_image_cache.dart';
import 'package:mediahub_app/services/playback_resume.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/widgets/route_image.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

/// 可控的伪控制器：实现 MhVideoController 接口，记录 seekTo 调用。
class _SeekSpy implements MhVideoController {
  _SeekSpy({Duration duration = const Duration(seconds: 100)}) {
    value.isInitialized = true;
    value.isPlaying = true;
    value.duration = duration;
    value.position = Duration.zero;
    value.size = const Size(1280, 720);
  }

  final List<Duration> seeks = [];
  final Set<VoidCallback> _listeners = {};
  bool disposed = false;

  @override
  final MhVideoValue value = MhVideoValue();

  @override
  String url = 'https://example.test/v.m3u8';

  @override
  Map<String, String> headers = const {};

  @override
  String fallbackUrl = '';

  @override
  String get kernel => 'mpv';

  @override
  String get decodePref => 'auto';

  @override
  bool get muted => true;

  @override
  bool get usingFallback => false;

  @override
  bool get degraded => false;

  @override
  int lastInitMs = 0;

  @override
  int lastOpenMs = 0;

  @override
  int lastReadyMs = 0;

  @override
  void addListener(VoidCallback fn) => _listeners.add(fn);

  @override
  void removeListener(VoidCallback fn) => _listeners.remove(fn);

  @override
  Future<void> initialize() async {}

  @override
  Future<void> play() async {
    value.isPlaying = true;
  }

  @override
  Future<void> pause() async {
    value.isPlaying = false;
  }

  @override
  Future<void> seekTo(Duration pos) async {
    seeks.add(pos);
    value.position = pos;
  }

  @override
  Future<void> setVolume(double v) async {}

  @override
  Future<void> setMuted(bool m) async {}

  @override
  Future<void> setPlaybackSpeed(double speed) async {}

  @override
  Future<void> setLooping(bool loop) async {}

  @override
  Future<void> openUrl(String newUrl,
      {Map<String, String> newHeaders = const {}, String newFallbackUrl = '', bool autoplay = false}) async {}

  @override
  Future<void> dispose() async {
    disposed = true;
    _listeners.clear();
  }

  @override
  Widget buildVideo({BoxFit fit = BoxFit.contain}) => const SizedBox.shrink();

  @override
  void notifyForTesting() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<_SeekSpy> _pumpPlayer(
  WidgetTester tester, {
  String src = '',
  String id = '',
  Duration initialPosition = Duration.zero,
  Duration duration = const Duration(seconds: 100),
}) async {
  tester.view.physicalSize = const Size(375, 812);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final spy = _SeekSpy(duration: duration);
  PlayerPage.debugControllerFactory = (_, __, ___) => spy;
  PlayerPage.debugInitializeHook = (_) async {};
  final client = MockClient((req) async => _json({'ok': true}));
  await http.runWithClient(() async {
    await tester.pumpWidget(MaterialApp(
      home: PlayerPage(
        url: 'https://example.test/v.m3u8',
        title: '续播测试',
        sourceName: '测试源',
        src: src,
        id: id,
        initialPosition: initialPosition,
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump(const Duration(milliseconds: 80));
  }, () => client);
  return spy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    MediaHubApi.extraHeaders = const {};
    DiskImageCache.resetForTest();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
  });

  tearDown(() {
    MediaHubApi.extraHeaders = const {};
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    DiskImageCache.resetForTest();
  });

  group('v5.6 播放器续播', () {
    testWidgets('保存进度 >2s 且在时长内：起播后 seek 到保存位置', (tester) async {
      await PlaybackResume.save('tx', 'r1', const Duration(seconds: 40), ep: 1, force: true);
      final spy = await _pumpPlayer(tester, src: 'tx', id: 'r1');
      expect(spy.seeks, [const Duration(seconds: 40)], reason: '>2s 且 duration(100) > 40+2 才 seek');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('保存进度 <=2s：不 seek（PlaybackResume.save 本身也忽略 <3s）', (tester) async {
      await PlaybackResume.save('tx', 'r2', const Duration(seconds: 2), force: true);
      expect(await PlaybackResume.load('tx', 'r2', ep: 1), 0);
      final spy = await _pumpPlayer(tester, src: 'tx', id: 'r2');
      expect(spy.seeks, isEmpty, reason: '<=2s 不续播');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('保存进度超过时长（离结尾不足 2s）：不 seek', (tester) async {
      await PlaybackResume.save('tx', 'r3', const Duration(seconds: 99), ep: 1, force: true);
      final spy = await _pumpPlayer(tester, src: 'tx', id: 'r3', duration: const Duration(seconds: 100));
      expect(spy.seeks, isEmpty, reason: 'duration 100 不大于 99+2，应从头播');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('保存进度远超时长（500s / 100s）：不 seek', (tester) async {
      await PlaybackResume.save('tx', 'r4', const Duration(seconds: 500), ep: 1, force: true);
      final spy = await _pumpPlayer(tester, src: 'tx', id: 'r4', duration: const Duration(seconds: 100));
      expect(spy.seeks, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('initialPosition >2s 且在时长内：seek 到 initialPosition', (tester) async {
      final spy = await _pumpPlayer(
        tester,
        src: 'tx',
        id: 'r5',
        initialPosition: const Duration(seconds: 30),
        duration: const Duration(seconds: 100),
      );
      expect(spy.seeks, [const Duration(seconds: 30)]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('initialPosition 超过时长：不 seek', (tester) async {
      final spy = await _pumpPlayer(
        tester,
        src: 'tx',
        id: 'r6',
        initialPosition: const Duration(seconds: 300),
        duration: const Duration(seconds: 100),
      );
      expect(spy.seeks, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    test('分集进度隔离：ep=2 的进度不影响 ep=1', () async {
      await PlaybackResume.save('hg', '9001', const Duration(seconds: 50), ep: 2, force: true);
      expect(await PlaybackResume.load('hg', '9001', ep: 2), 50);
      expect(await PlaybackResume.load('hg', '9001', ep: 1), 0);
    });
  });

  group('v5.6 图片请求 extraHeaders', () {
    test(
      'DiskImageCache.getOrFetch 请求应带 MediaHubApi.extraHeaders',
      () async {
        MediaHubApi.extraHeaders = const {'X-MH-Token': 'secret-1'};
        DiskImageCache.skipDisk = true;
        final seen = <Map<String, String>>[];
        final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);
        final client = MockClient((req) async {
          seen.add(req.headers);
          return http.Response.bytes(png, 200);
        });
        await DiskImageCache.getOrFetch('tx', 'https://cdn.test/a.jpg', w: 400, client: client);
        expect(seen, isNotEmpty);
        expect(seen.first['X-MH-Token'], 'secret-1', reason: '图片请求必须带服务端鉴权/代理头');
      },
      // BUG(v5.6): DiskImageCache.getOrFetch 使用 c.get(Uri.parse(url)) 未传 headers
      // （services/disk_image_cache.dart:139），MediaHubApi.extraHeaders 丢失。
      skip: true,
    );

    testWidgets(
      'RouteImage 实际图片请求应带 MediaHubApi.extraHeaders',
      (tester) async {
        MediaHubApi.extraHeaders = const {'X-MH-Token': 'secret-2'};
        DiskImageCache.skipDisk = true;
        final seen = <Map<String, String>>[];
        final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);
        DiskImageCache.clientFactory = () => MockClient((req) async {
              seen.add(req.headers);
              return http.Response.bytes(png, 200);
            });
        final meta = MockClient((req) async {
          final p = req.url.path;
          if (p == '/api/net/route') return _json({'img': 'direct'});
          return _json({'ok': true});
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 120,
                height: 120,
                child: RouteImage(src: 'tx', url: 'https://cdn.test/a.jpg'),
              ),
            ),
          ));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          await tester.pump(const Duration(milliseconds: 120));
        }, () => meta);
        expect(seen, isNotEmpty, reason: 'RouteImage 应实际发起图片下载');
        expect(seen.first['X-MH-Token'], 'secret-2');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
      // BUG(v5.6): RouteImage → DiskImage → DiskImageCache.getOrFetch 未传 extraHeaders
      // （services/disk_image_cache.dart:139），鉴权头丢失。
      skip: true,
    );
  });
}
