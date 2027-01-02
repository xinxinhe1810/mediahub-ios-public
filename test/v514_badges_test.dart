import 'dart:convert';

import 'package:flutter/material.dart' hide Badge;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/theme/tokens.dart';
import 'package:mediahub_app/widgets/media_card.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester, {Size size = const Size(375, 812)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  await tester.pump();
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

bool _overlaps(Rect a, Rect b) => a.intersect(b).width > 0.05 && a.intersect(b).height > 0.05;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackSettings.resetForTest();
    RoutePrefs.clearMemoryCache();
    MediaHubApi.clearDetailCache();
    MediaHubPlayInfoApi.clearCache();
    UiLayout.resetForTest();
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  group('v5.15 服务端时长 badge 与本地 corner 去重', () {
    testWidgets('dy 卡片服务端 br 时长已存在时，本地时长不再重复渲染', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'dy1',
                  'title': '抖阴视频',
                  'duration': '2:29',
                  'badges': [
                    {'slot': 'br', 'text': '2:29', 'tone': 'white', 'priority': 22},
                  ],
                }),
                src: 'dy',
                videoRatio: true,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('2:29'), findsOneWidget);
      expect(find.text('dy'), findsOneWidget);
    });

    testWidgets('右上数量标以服务端 counts 为准，客户端不自行推算', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'srv1',
                  'title': '服务端数量',
                  'type': 'video',
                  'imgs': 8,
                  'videos': 1,
                  'counts': ['3图'],
                }),
                src: 'mds',
                videoRatio: false,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('3图'), findsOneWidget);
      expect(find.text('8图'), findsNothing);
      expect(find.text('1视频'), findsNothing);
    });

    testWidgets('数量标只保留右上角一份（服务端 badges 不再下发 N图）', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'mds1',
                  'title': 'mds 帖子',
                  'type': 'gallery',
                  'imgs': 8,
                  'videos': 1,
                  'badges': [
                    {'slot': 'tl', 'text': '已预热', 'tone': 'info', 'priority': 30},
                  ],
                }),
                src: 'mds',
                videoRatio: false,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('8图'), findsOneWidget);
      expect(find.text('1视频'), findsOneWidget);
      expect(find.text('已预热'), findsOneWidget);
    });

    testWidgets('服务端无 br 时仍渲染本地时长集数标签', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'x1',
                  'title': '无 br badge',
                  'duration': '3:10',
                  'badges': [
                    {'slot': 'bl', 'text': '视频', 'tone': 'info', 'priority': 10},
                  ],
                }),
                src: 'tx',
                videoRatio: true,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('3:10'), findsOneWidget);
    });
  });

  group('v5.14 服务端 badges 解析与槽位渲染', () {
    test('解析 Badge 字段（text/tone/slot/priority），含图集已预热/未预热', () {
      final item = MediaItem.fromJson({
        'id': 'g1',
        'title': '图集',
        'badges': [
          {'slot': 'tl', 'text': '已预热', 'tone': 'brand', 'priority': 10},
          {'slot': 'br', 'text': '未预热', 'tone': 'info', 'priority': 5},
          {'slot': 'bl', 'text': '3 图', 'tone': 'accent', 'priority': 1},
        ],
      });
      expect(item.serverBadges.length, 3);
      final b0 = item.serverBadges[0];
      expect(b0.text, '已预热');
      expect(b0.tone, 'brand');
      expect(b0.slot, 'tl');
      expect(b0.priority, 10);
      expect(item.serverBadges[1].text, '未预热');
      expect(item.serverBadges[1].slot, 'br');
      expect(item.serverBadges[2].slot, 'bl');
      // 兼容本地 badges getter：有服务端 badges 时按其 priority 顺序输出
      expect(item.badges, ['已预热', '未预热', '3 图']);
    });

    testWidgets('列表卡片按 tl/bl/br 渲染在正确槽位，tone 透传，标题不被覆盖', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'g1',
                  'title': '图集标题',
                  'badges': [
                    {'slot': 'tl', 'text': '已预热', 'tone': 'brand', 'priority': 10},
                    {'slot': 'bl', 'text': '未预热', 'tone': 'info', 'priority': 5},
                    {'slot': 'br', 'text': '共 12 集', 'tone': 'accent', 'priority': 1},
                  ],
                }),
                src: 'tx',
                videoRatio: false,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();

      final cover = tester.getRect(find.byKey(const ValueKey('media-card-cover-g1')));
      final tl = tester.getRect(find.text('已预热'));
      final bl = tester.getRect(find.text('未预热'));
      final br = tester.getRect(find.text('共 12 集'));
      final title = tester.getRect(find.text('图集标题'));

      // tl 左上
      expect(tl.left >= cover.left && tl.top >= cover.top, isTrue);
      expect(tl.center.dy < cover.center.dy && tl.center.dx < cover.center.dx, isTrue);
      // bl 左下
      expect(bl.center.dy > cover.center.dy && bl.center.dx < cover.center.dx, isTrue);
      // br 右下
      expect(br.center.dy > cover.center.dy && br.center.dx > cover.center.dx, isTrue);
      // 都在封面内且不压标题
      for (final r in [tl, bl, br]) {
        expect(cover.contains(r.topLeft) && cover.contains(r.bottomRight), isTrue);
        expect(r.bottom <= title.top + 0.01, isTrue);
      }
      // 三槽互相不重叠
      expect(_overlaps(tl, bl), isFalse);
      expect(_overlaps(tl, br), isFalse);
      expect(_overlaps(bl, br), isFalse);
      // tone 透传到 BadgePill
      expect(tester.widget<BadgePill>(find.widgetWithText(BadgePill, '已预热')).tone, 'brand');
      expect(tester.widget<BadgePill>(find.widgetWithText(BadgePill, '未预热')).tone, 'info');
      expect(tester.widget<BadgePill>(find.widgetWithText(BadgePill, '共 12 集')).tone, 'accent');
    });

    testWidgets('图集列表项按服务端 badges 显示已预热/未预热', (tester) async {
      _setPhone(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: GalleryPage()));
        await _settle(tester);
        expect(find.text('已预热'), findsNWidgets(2));
        expect(find.text('未预热'), findsNWidgets(2));
      }, () => MockClient((req) async {
        if (req.url.path == '/api/gal/list') {
          return _json([
            {
              'id': 7,
              'name': '图集甲',
              'count': 6,
              'badges': [
                {'slot': 'tl', 'text': '已预热', 'tone': 'brand', 'priority': 10},
                {'slot': 'br', 'text': '未预热', 'tone': 'info', 'priority': 5},
              ],
            },
            {
              'id': 8,
              'name': '图集乙',
              'count': 4,
              'badges': [
                {'slot': 'tl', 'text': '已预热', 'tone': 'brand', 'priority': 10},
                {'slot': 'br', 'text': '未预热', 'tone': 'info', 'priority': 5},
              ],
            },
          ]);
        }
        return _json({});
      }));
      expect(find.text('6 图'), findsOneWidget);
      expect(find.text('4 图'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.14 卡片最多 3 个、同槽不重叠不溢出', () {
    testWidgets('超过 3 个时按 priority 丢弃低优先级；同槽单行省略且互不重叠', (tester) async {
      _setPhone(tester);
      const longText = '非常非常非常非常非常非常长的预热状态标记';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 220,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'm1',
                  'title': '卡片标题',
                  'badges': [
                    {'slot': 'tl', 'text': longText, 'tone': 'brand', 'priority': 99},
                    {'slot': 'tl', 'text': '高优先', 'tone': 'brand', 'priority': 90},
                    {'slot': 'tl', 'text': '次优先', 'tone': 'info', 'priority': 80},
                    {'slot': 'bl', 'text': '低优先A', 'tone': 'dark', 'priority': 10},
                    {'slot': 'br', 'text': '低优先B', 'tone': 'accent', 'priority': 5},
                  ],
                }),
                src: 'tx',
                videoRatio: false,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 只展示 priority 最高的 3 个
      expect(find.text(longText), findsOneWidget);
      expect(find.text('高优先'), findsOneWidget);
      expect(find.text('次优先'), findsOneWidget);
      expect(find.text('低优先A'), findsNothing);
      expect(find.text('低优先B'), findsNothing);

      final cover = tester.getRect(find.byKey(const ValueKey('media-card-cover-m1')));
      final r1 = tester.getRect(find.text(longText));
      final r2 = tester.getRect(find.text('高优先'));
      final r3 = tester.getRect(find.text('次优先'));

      // 全部在封面内，长文案被宽度限制并单行省略（不溢出、不出界）
      for (final r in [r1, r2, r3]) {
        expect(cover.contains(r.topLeft), isTrue);
        expect(r.right <= cover.right + 0.01, isTrue);
        expect(r.left >= cover.left - 0.01, isTrue);
        expect(r.bottom <= cover.bottom + 0.01, isTrue);
      }
      expect(r1.width <= cover.width - 44, isTrue, reason: '左上槽位为右上角按钮预留空间');
      // 同槽纵向排列，两两不重叠
      expect(_overlaps(r1, r2), isFalse);
      expect(_overlaps(r1, r3), isFalse);
      expect(_overlaps(r2, r3), isFalse);

      // 标题在封面下方，不被角标压住
      final title = tester.getRect(find.text('卡片标题'));
      expect(r3.bottom <= title.top + 0.01, isTrue);
    });

    testWidgets('bl/br 同底槽不重叠，长文案不越界', (tester) async {
      _setPhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: MediaCard(
                item: MediaItem.fromJson({
                  'id': 'm2',
                  'title': '标题二',
                  'badges': [
                    {'slot': 'bl', 'text': '左侧很长很长的角标文案', 'tone': 'info', 'priority': 9},
                    {'slot': 'br', 'text': '右侧很长很长的角标文案', 'tone': 'accent', 'priority': 8},
                  ],
                }),
                src: 'tx',
                videoRatio: true,
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final cover = tester.getRect(find.byKey(const ValueKey('media-card-cover-m2')));
      final bl = tester.getRect(find.text('左侧很长很长的角标文案'));
      final br = tester.getRect(find.text('右侧很长很长的角标文案'));
      expect(_overlaps(bl, br), isFalse);
      for (final r in [bl, br]) {
        expect(cover.contains(r.topLeft) && cover.contains(r.bottomRight), isTrue);
      }
      expect(bl.width <= cover.width / 2, isTrue);
      expect(br.width <= cover.width / 2, isTrue);
    });
  });

  group('v5.14 无 badges 时回退旧逻辑', () {
    testWidgets('本地推导 badges 仍渲染在左上，来源/时长标签保持不变', (tester) async {
      _setPhone(tester);
      const item = MediaItem(
        id: 'old1',
        title: '旧卡片',
        cover: '',
        src: 'tx',
        vip: true,
        dl: 2,
        follow: true,
        eps: 12,
      );
      expect(item.serverBadges, isEmpty);
      expect(item.badges, containsAll(['VIP', '下载中', '追更中']));

      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 220,
              child: MediaCard(item: item, src: 'tx', videoRatio: false),
            ),
          ),
        ),
      ));
      await tester.pump();

      // 旧逻辑：左上最多 2 个本地 badge
      expect(find.text('VIP'), findsOneWidget);
      expect(find.text('下载中'), findsOneWidget);
      expect(find.text('追更中'), findsNothing);
      // 旧逻辑不走服务端槽位组件
      expect(find.byKey(const ValueKey('card-badges-old1')), findsNothing);
      // 来源/时长标签保持
      expect(find.text('tx'), findsOneWidget);
      expect(find.text('共 12 集'), findsOneWidget);

      final cover = tester.getRect(find.byKey(const ValueKey('media-card-cover-old1')));
      final vip = tester.getRect(find.text('VIP'));
      expect(vip.left >= cover.left && vip.top >= cover.top, isTrue);
      expect(vip.center.dy < cover.center.dy, isTrue);
    });
  });

  group('v5.14 详情页扁平依次排列', () {
    testWidgets('详情页用同一套 badges 去掉 slot，按 priority 横向依次排列并 Wrap 换行', (tester) async {
      _setPhone(tester);
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: 'v100', title: '详情标题', cover: '', src: 'tx'),
          ),
        ));
        await _settle(tester);

        expect(find.text('角标低'), findsOneWidget);
        expect(find.text('角标高'), findsOneWidget);
        expect(find.text('角标中'), findsOneWidget);

        final wrap = find.byKey(const ValueKey('detail-badges'));
        expect(wrap, findsOneWidget);
        expect(tester.widget<Wrap>(wrap).children.length, 3, reason: '详情页展示全部 badges，不按 slot 丢弃');

        // 按 priority 降序横向依次排列（同处一行，x 递增）
        final hi = tester.getRect(find.text('角标高'));
        final mid = tester.getRect(find.text('角标中'));
        final low = tester.getRect(find.text('角标低'));
        expect(hi.center.dx < mid.center.dx, isTrue);
        expect(mid.center.dx < low.center.dx, isTrue);
        expect((hi.center.dy - mid.center.dy).abs() < 1.0, isTrue);
        expect((mid.center.dy - low.center.dy).abs() < 1.0, isTrue);
        // tone 透传
        expect(tester.widget<BadgePill>(find.widgetWithText(BadgePill, '角标高')).tone, 'brand');
        expect(tester.widget<BadgePill>(find.widgetWithText(BadgePill, '角标中')).tone, 'gold');
        expect(tester.widget<BadgePill>(find.widgetWithText(BadgePill, '角标低')).tone, 'danger');
      }, () => MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'id': 'v100',
            'title': '详情标题',
            'desc': '',
            'cover': '',
            'playable': false,
            'eps': [
              {'ep': 1, 'id': 'e1'},
            ],
            'badges': [
              {'slot': 'bl', 'text': '角标低', 'tone': 'danger', 'priority': 1},
              {'slot': 'tl', 'text': '角标高', 'tone': 'brand', 'priority': 9},
              {'slot': 'br', 'text': '角标中', 'tone': 'gold', 'priority': 5},
            ],
          });
        }
        if (p == '/api/s/done_eps') return _json({'eps': const []});
        if (p == '/api/sub/list' || p == '/api/follow/author/list' || p == '/api/s/related') return _json(const []);
        if (p == '/api/taste/state') return _json({});
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      }));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('详情页 badges 过多时 Wrap 自动换行，不溢出', (tester) async {
      _setPhone(tester, size: const Size(320, 700));
      final tx = sources.firstWhere((s) => s.key == 'tx');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: tx,
            item: const MediaItem(id: 'v200', title: '换行详情', cover: '', src: 'tx'),
          ),
        ));
        await _settle(tester);
        expect(tester.takeException(), isNull);
        final wrap = find.byKey(const ValueKey('detail-badges'));
        expect(wrap, findsOneWidget);
        final wrapRect = tester.getRect(wrap);
        for (final t in ['换行一', '换行二', '换行三', '换行四']) {
          final r = tester.getRect(find.text(t));
          expect(r.left >= wrapRect.left - 1 && r.right <= wrapRect.right + 1, isTrue);
        }
        final r1 = tester.getRect(find.text('换行一'));
        final r4 = tester.getRect(find.text('换行四'));
        expect(r4.center.dy > r1.center.dy, isTrue, reason: '放不下时自动换行');
      }, () => MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          return _json({
            'id': 'v200',
            'title': '换行详情',
            'desc': '',
            'cover': '',
            'playable': false,
            'eps': [
              {'ep': 1, 'id': 'e1'},
            ],
            'badges': [
              {'slot': 'tl', 'text': '换行一', 'tone': 'brand', 'priority': 4},
              {'slot': 'tl', 'text': '换行二', 'tone': 'info', 'priority': 3},
              {'slot': 'tl', 'text': '换行三', 'tone': 'success', 'priority': 2},
              {'slot': 'tl', 'text': '换行四', 'tone': 'white', 'priority': 1},
            ],
          });
        }
        if (req.url.path == '/api/s/done_eps') return _json({'eps': const []});
        if (req.url.path == '/api/sub/list' || req.url.path == '/api/follow/author/list' || req.url.path == '/api/s/related') return _json(const []);
        if (req.url.path == '/api/taste/state') return _json({});
        if (req.url.path == '/api/ui/layout') return _json({});
        return _json({});
      }));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('BadgePill tone 映射到主题色语义', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              BadgePill('A', tone: 'brand'),
              BadgePill('B', tone: 'accent'),
              BadgePill('C', tone: 'info'),
              BadgePill('D', tone: 'danger'),
              BadgePill('E', tone: 'success'),
              BadgePill('F', tone: 'gold'),
              BadgePill('G', tone: 'dark'),
              BadgePill('H', tone: 'white'),
            ],
          ),
        ),
      ));
      Color bgOf(String label) {
        final c = tester.widget<Container>(find.descendant(
          of: find.widgetWithText(BadgePill, label),
          matching: find.byType(Container),
        ).first);
        return (c.decoration! as BoxDecoration).color!;
      }

      expect(bgOf('A'), AppColors.brand.withValues(alpha: .92));
      expect(bgOf('B'), AppColors.accent);
      expect(bgOf('C'), AppColors.info);
      expect(bgOf('D'), AppColors.danger);
      expect(bgOf('E'), AppColors.success);
      expect(bgOf('F'), const Color(0xFFD9A441));
      expect(bgOf('G'), const Color(0xA6000000));
      expect(bgOf('H'), Colors.white.withValues(alpha: .88));
    });
  });
}
