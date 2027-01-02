import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/image_viewer_page.dart';
import 'package:mediahub_app/widgets/route_image.dart';
import 'package:mediahub_app/services/disk_image_cache.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('v5.17 列表不再出现「可播放」兜底 badge', () {
    final m = MediaItem.fromJson({
      'id': '1',
      'src': 'tx',
      'title': 't',
      'type': 'video',
      'playable': true,
    });
    expect(m.badges, isNot(contains('可播放')));
  });

  testWidgets('v5.17 放大图加载失败不显示「原图 ✓」，提供重新加载按钮', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: ImageViewerPage(images: ['https://invalid.test/a.jpg'], initialIndex: 0),
    ));
    await tester.pump();
    // 外链缩略图与原图同址，但未真正加载成功前不能显示已就绪
    expect(find.text('原图 ✓'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('原图 ✓'), findsNothing);
    expect(find.byKey(const ValueKey('viewer-img-retry')), findsOneWidget);
    expect(find.byIcon(Icons.refresh_rounded), findsWidgets);
    expect(find.text('重新加载'), findsNothing);
    expect(find.text('原图重试'), findsNothing);
  });

  testWidgets('v5.17 RouteImage 失败态出现重试按钮', (tester) async {
    SharedPreferences.setMockInitialValues({});
    RoutePrefs.clearMemoryCache();
    DiskImageCache.resetForTest();
    DiskImageCache.skipDisk = true;
    var attempts = 0;
    DiskImageCache.clientFactory = () => MockClient((req) async {
      attempts++;
      throw Exception('boom');
    });
    await RoutePrefs.setManualImg('tx', 'proxy');
    RouteImage.debugForceWebViewBusy = true;
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 150,
          height: 150,
          child: RouteImage(src: 'tx', url: '/api/plugins/media/tx/1/0'),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('重试'), findsNothing, reason: '详情/列表裂图不提供重试按钮，改为放大图成功后自动自愈');
    final before = attempts;
    RouteImage.broadcastHeal();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(attempts, greaterThan(before), reason: '放大原图成功后广播自愈，失败缩略图重新请求');
    DiskImageCache.resetForTest();
    RouteImage.debugForceWebViewBusy = false;
  });
}
