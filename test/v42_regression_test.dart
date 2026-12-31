import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/services/playback_resume.dart';
import 'package:mediahub_app/widgets/confirm_unlike.dart';
import 'package:mediahub_app/screens/image_viewer_page.dart';
import 'package:mediahub_app/screens/player_page.dart';
import 'package:mediahub_app/player/mh_video.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/widgets/archive_status_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MediaHub v4.2 Flutter regression tests', () {
    test('T09: PlaybackResume isolates progress per logical episode and keeps ep1 legacy fallback', () async {
      SharedPreferences.setMockInitialValues({'mh_resume_hg_9001': 45});
      // Legacy fallback on ep=1
      expect(await PlaybackResume.load('hg', '9001', ep: 1), 45);
      // Save independent positions for ep 3 and ep 27
      await PlaybackResume.save('hg', '9001', const Duration(seconds: 72), ep: 3, force: true);
      await PlaybackResume.save('hg', '9001', const Duration(seconds: 12), ep: 27, force: true);

      expect(await PlaybackResume.load('hg', '9001', ep: 3), 72);
      expect(await PlaybackResume.load('hg', '9001', ep: 27), 12);
    });

    testWidgets('T02: confirmUnlike defaults to keeping favorite and requires explicit destructive tap', (tester) async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result = await confirmUnlike(ctx, title: '潮汐来信');
              },
              child: const Text('trigger'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('trigger'));
      await tester.pumpAndSettle();
      expect(find.text('取消喜欢《潮汐来信》？'), findsOneWidget);
      await tester.tap(find.text('保留喜欢'));
      await tester.pumpAndSettle();
      expect(result, isFalse);

      await tester.tap(find.text('trigger'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消喜欢'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('T07: ImageViewerPage shows "进入详情 ›" for collection items and invokes callback with active index', (tester) async {
      int? openedIdx;
      await tester.pumpWidget(
        MaterialApp(
          home: ImageViewerPage(
            images: const ['https://example.com/1.jpg', 'https://example.com/2.jpg'],
            initialIndex: 1,
            hasChildAt: (i) => i == 1,
            onOpenChild: (i) => openedIdx = i,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('进入详情 ›'), findsOneWidget);
      await tester.tap(find.text('进入详情 ›'));
      expect(openedIdx, 1);
    });

    testWidgets('T09: PlayerPage 竖屏全屏展示底部进度/控制条，选集抽屉单列 222pt', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ctrl = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
      ctrl.value.isInitialized = true;
      final eps = List.generate(80, (i) => Episode(id: 'e${i + 1}', ep: i + 1, title: '第 ${i + 1} 集'));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '暮色列车',
          sourceName: '青柚',
          src: 'tx',
          id: '1',
          initialEp: 3,
          episodes: eps,
          controller: ctrl,
        ),
      ));
      await tester.pump();
      expect(find.text('选集 3/80'), findsOneWidget);
      expect(find.text('上一集'), findsOneWidget);
      expect(find.text('下一集'), findsOneWidget);
      expect(find.text('快退 10 秒'), findsNothing, reason: '竖屏不显示横屏步进标签');
      await tester.tap(find.text('选集 3/80'));
      await tester.pump();
      expect(find.text('选集 · 第 3 集'), findsOneWidget);
      expect(find.text('1–24'), findsOneWidget);
      expect(find.byWidgetPredicate((w) => w is Positioned && w.width == 222), findsOneWidget);
      // 清理定时器
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('T09: PlayerPage 横屏展示快退/快进标签与 222pt 单列抽屉', (tester) async {
      tester.view.physicalSize = const Size(812, 375);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ctrl = MhVideoController.networkUrl(Uri.parse('https://example.test/v.m3u8'));
      ctrl.value.isInitialized = true;
      final eps = List.generate(80, (i) => Episode(id: 'e${i + 1}', ep: i + 1, title: ''));
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          url: 'https://example.test/v.m3u8',
          title: '暮色列车',
          sourceName: '青柚',
          src: 'tx',
          id: '1',
          initialEp: 1,
          episodes: eps,
          controller: ctrl,
        ),
      ));
      await tester.pump();
      expect(find.text('快退 10 秒'), findsOneWidget);
      expect(find.text('快进 10 秒'), findsOneWidget);
      await tester.tap(find.text('选集 1/80'));
      await tester.pump();
      expect(find.byWidgetPredicate((w) => w is Positioned && w.width == 222), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('ArchiveStatusBar 部分保存展示缺项重试，verified 时不渲染', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(
            children: const [
              ArchiveStatusBar(
                archive: {
                  'archiveId': 'a1',
                  'state': 'partial',
                  'verified': 2,
                  'required': 4,
                  'missing': ['poster', 'nfo'],
                },
              ),
              ArchiveStatusBar(archive: {'archiveId': 'a2', 'state': 'verified'}),
            ],
          ),
        ),
      ));
      await tester.pump();
      expect(find.textContaining('部分保存 · 已校验 2/4'), findsOneWidget);
      expect(find.text('只重试缺项 ›'), findsOneWidget);
      expect(find.textContaining('正在保存到 NAS'), findsNothing);
      expect(find.byType(ArchiveStatusBar), findsNWidgets(2));
    });
  });
}
