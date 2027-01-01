import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/state/privacy.dart';

MhVideoController _fakeCtrl({
  bool playing = true,
  Duration position = const Duration(seconds: 5),
  Duration duration = const Duration(seconds: 100),
}) {
  final c = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
  c.value.isInitialized = true;
  c.value.isPlaying = playing;
  c.value.duration = duration;
  c.value.position = position;
  c.value.size = const Size(1280, 720);
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
    Privacy.enabled.value = false;
  });

  tearDown(() {
    Privacy.enabled.value = false;
    PlayerPage.debugControllerFactory = null;
    PlayerPage.debugInitializeHook = null;
    PlayerPage.debugOpenUrlHook = null;
  });

  group('v5.6 P0 播放进度实时刷新', () {
    testWidgets('播放 5s→15s：进度文案与 Slider 值随位置更新', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = _fakeCtrl(position: const Duration(seconds: 5));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '进度',
          sourceName: '测试源',
          controller: c,
        ),
      ));
      await tester.pump();

      expect(find.text('00:05'), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).value, 5000);

      // 模拟播放 5 秒（位置不动，仅时钟走）
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('00:05'), findsOneWidget);

      // 位置推进到 15s，ticker 刷新 UI
      c.value.position = const Duration(seconds: 15);
      c.notifyForTesting();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('00:15'), findsOneWidget);
      expect(tester.widget<Slider>(find.byType(Slider)).value, 15000);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('暂停后 ticker 停止：位置静默变化不再刷新 UI', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = _fakeCtrl(position: const Duration(seconds: 5));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '暂停',
          sourceName: '测试源',
          controller: c,
        ),
      ));
      await tester.pump();
      c.value.position = const Duration(seconds: 15);
      c.notifyForTesting();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('00:15'), findsOneWidget);

      // 暂停：ticker 应停止
      c.value.isPlaying = false;
      c.notifyForTesting();
      await tester.pump(const Duration(milliseconds: 100));
      c.value.position = const Duration(seconds: 25);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('00:15'), findsOneWidget, reason: '暂停态不应定期重建');
      expect(tester.widget<Slider>(find.byType(Slider)).value, 15000);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('拖动进度条时冻结：位置前进也不覆盖拖动值', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = _fakeCtrl(position: const Duration(seconds: 5));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '拖动',
          sourceName: '测试源',
          controller: c,
        ),
      ));
      await tester.pump();

      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChangeStart?.call(40000);
      await tester.pump();
      expect(find.text('00:05'), findsOneWidget, reason: '拖动中时间文案仍显示当前播放位置');
      expect(tester.widget<Slider>(find.byType(Slider)).value, 40000);

      c.value.position = const Duration(seconds: 30);
      c.notifyForTesting();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.widget<Slider>(find.byType(Slider)).value, 40000,
          reason: '拖动期间位置刷新必须冻结');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 P1 蒙眼隐私：暂停 + 封面提示 + 恢复', () {
    testWidgets('开蒙眼暂停并显示模糊封面提示，关闭后继续播放', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = _fakeCtrl(position: const Duration(seconds: 10));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '蒙眼',
          sourceName: '测试源',
          cover: 'https://cdn.test/cover.jpg',
          controller: c,
        ),
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('player-privacy-cover')), findsNothing);

      // 打开蒙眼
      Privacy.enabled.value = true;
      await tester.pump();
      expect(c.value.isPlaying, isFalse, reason: '蒙眼时必须暂停，避免声音继续');
      expect(find.byKey(const ValueKey('player-privacy-cover')), findsOneWidget);
      expect(find.text('已开启隐私蒙眼'), findsOneWidget);
      expect(find.textContaining('播放已暂停'), findsOneWidget);

      // 关闭蒙眼：原播放状态应恢复
      Privacy.enabled.value = false;
      await tester.pump();
      expect(c.value.isPlaying, isTrue, reason: '原状态是播放，关闭蒙眼后继续');
      expect(find.byKey(const ValueKey('player-privacy-cover')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('原本暂停则关闭蒙眼后不自动播放', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = _fakeCtrl(playing: false, position: const Duration(seconds: 10));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '蒙眼暂停',
          sourceName: '测试源',
          controller: c,
        ),
      ));
      await tester.pump();
      // 页面打开后会起播；手动暂停后再测蒙眼
      await c.pause();
      await tester.pump();

      Privacy.enabled.value = true;
      await tester.pump();
      expect(find.byKey(const ValueKey('player-privacy-cover')), findsOneWidget);
      Privacy.enabled.value = false;
      await tester.pump();
      expect(c.value.isPlaying, isFalse, reason: '原状态是暂停，不应自动恢复播放');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('页面打开时已开启蒙眼：起播阶段即保持暂停并显示提示', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Privacy.enabled.value = true;
      PlayerPage.debugControllerFactory = (_, __, ___) => _fakeCtrl();
      PlayerPage.debugInitializeHook = (_) async {};
      await tester.pumpWidget(const MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '蒙眼直开',
          sourceName: '测试源',
          src: 'tx',
          id: '1',
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('player-privacy-cover')), findsOneWidget);
      expect(find.text('已开启隐私蒙眼'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
