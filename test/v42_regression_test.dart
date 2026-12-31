import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/services/playback_resume.dart';
import 'package:mediahub_app/widgets/confirm_unlike.dart';
import 'package:mediahub_app/screens/image_viewer_page.dart';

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
  });
}
