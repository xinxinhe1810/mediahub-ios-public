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
import 'package:mediahub_app/screens/agg_list_page.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/widgets/dir_card.dart';
import 'package:mediahub_app/widgets/img_placeholder.dart';
import 'package:mediahub_app/widgets/media_card.dart';
import 'package:mediahub_app/widgets/route_image.dart';

http.Response _json(Object? body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 900);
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
    UiLayout.resetForTest();
    Privacy.enabled.value = false;
    DetailPage.debugWarmHook = null;
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  group('全站筛选面板：一级独占一行 + 二级缩进 + 父不勾选 + 冗余隐藏', () {
    MockClient client(List<List<String>> fCalls) => MockClient((req) async {
          if (req.url.path == '/api/agg/filters') {
            return _json({
              'sources': [
                {
                  'src': '98t',
                  'name': '98堂',
                  'tabs': [
                    {
                      'key': 'bforum',
                      'label': '论坛板块',
                      'cats': [
                        {'id': 'c1', 'name': '原创自拍区'},
                        {'id': 'c2', 'name': '成人文学'},
                      ],
                    },
                    {
                      'key': 'b103',
                      'label': '高清中文字幕',
                      'cats': [
                        {'id': 'c3', 'name': '高清中文字幕'},
                      ],
                    },
                    {'key': 'simple', 'label': '综合讨论'},
                  ],
                },
              ],
            });
          }
          if (req.url.path == '/api/agg/list') {
            fCalls.add(List<String>.from(req.url.queryParametersAll['f'] ?? const []));
            return _json({
              'items': [
                {'id': '1', 'title': '帖子1', 'src': '98t'},
              ],
              'has_more': false,
            });
          }
          return _json({});
        });

    testWidgets('一级 tab 各占一行、二级缩进、选二级不勾选父、同名二级隐藏、已选计数正确', (tester) async {
      _setPhone(tester);
      final calls = <List<String>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggListPage(kind: 'videos')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('已选 0 项'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('agg-filter-row-98t')));
        await tester.pump();

        final tab1 = find.byKey(const ValueKey('agg-filter-tab-98t-bforum'));
        final tab2 = find.byKey(const ValueKey('agg-filter-tab-98t-b103'));
        final tab3 = find.byKey(const ValueKey('agg-filter-tab-98t-simple'));
        expect(tab1, findsOneWidget);
        expect(tab2, findsOneWidget);
        expect(tab3, findsOneWidget);
        // 每个一级 tab 独占一行（整行宽、纵向分开、字体加粗）
        expect(tester.getSize(tab1).width, greaterThan(300));
        expect(tester.getTopLeft(tab2).dy, greaterThan(tester.getBottomLeft(tab1).dy));
        expect(tester.getTopLeft(tab3).dy, greaterThan(tester.getBottomLeft(tab2).dy));
        final tabTitle = tester.widget<Text>(
          find.descendant(of: tab1, matching: find.text('论坛板块')),
        );
        expect(tabTitle.style?.fontWeight, FontWeight.w700);
        expect(tabTitle.style?.fontSize ?? 0, greaterThanOrEqualTo(13));

        // 二级分类缩进在父 tab 下面；同名冗余二级（b103/高清中文字幕）隐藏
        final cat = find.byKey(const ValueKey('agg-filter-cat-98t-bforum-原创自拍区'));
        expect(cat, findsOneWidget);
        expect(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-成人文学')), findsOneWidget);
        expect(tester.getTopLeft(cat).dy, greaterThan(tester.getBottomLeft(tab1).dy));
        expect(tester.getTopLeft(cat).dx, greaterThan(tester.getTopLeft(tab1).dx + 8), reason: '二级分类需缩进');
        expect(find.byKey(const ValueKey('agg-filter-cat-98t-b103-高清中文字幕')), findsNothing,
            reason: '仅一个且与一级 tab 同名的二级分类隐藏');

        // 选二级：父 tab 不渲染为勾选态
        await tester.tap(cat);
        await tester.pump();
        expect(find.text('已选 1 项'), findsOneWidget);
        expect(find.text('应用（1）'), findsOneWidget);
        expect(
          find.descendant(of: tab1, matching: find.byIcon(Icons.check_circle_rounded)),
          findsNothing,
          reason: '选二级分类时父 tab 不勾选',
        );
        expect(
          find.descendant(of: tab1, matching: find.byIcon(Icons.radio_button_unchecked)),
          findsOneWidget,
        );
        expect(tester.widget<FilterChip>(cat).selected, isTrue);

        // 多选二级并集：计数 2
        await tester.tap(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-成人文学')));
        await tester.pump();
        expect(find.text('已选 2 项'), findsOneWidget);
        expect(find.text('应用（2）'), findsOneWidget);
        expect(
          find.descendant(of: tab1, matching: find.byIcon(Icons.check_circle_rounded)),
          findsNothing,
          reason: '多个二级选中时父 tab 仍不勾选',
        );

        // 选整个一级 tab（b103）：勾选态出现，计数 3
        await tester.tap(tab2);
        await tester.pump();
        expect(find.text('已选 3 项'), findsOneWidget);
        expect(
          find.descendant(of: tab2, matching: find.byIcon(Icons.check_circle_rounded)),
          findsOneWidget,
        );

        // 应用后请求带二级并集 + 整个 tab
        await tester.tap(find.text('应用（3）'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(calls.last, containsAll([
          '98t:bforum:原创自拍区',
          '98t:bforum:成人文学',
          '98t:b103',
        ]));

        // 重新打开：含已选条件的来源默认展开，已选计数恢复
        await tester.tap(find.byKey(const ValueKey('agg-filter-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('已选 3 项'), findsOneWidget);
        expect(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-原创自拍区')), findsOneWidget);
        expect(tester.widget<FilterChip>(find.byKey(const ValueKey('agg-filter-cat-98t-bforum-原创自拍区'))).selected, isTrue);
      }, () => client(calls));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('cos 目录卡封面', () {
    testWidgets('模特/标签目录卡有 cover 时渲染封面图，无 cover 保持文字卡', (tester) async {
      _setPhone(tester);
      const items = [
        MediaItem(
          id: 'a:foo',
          title: 'FooArtist',
          cover: '/files/mediahub/cos/covers/foo.jpg',
          src: 'cos',
          desc: '12 albums',
        ),
        MediaItem(
          id: 't:gravure',
          title: 'Gravure',
          cover: '/files/mediahub/cos/covers/gravure.jpg',
          src: 'cos',
          desc: '4724 albums',
        ),
        MediaItem(id: 'a:bar', title: 'BarArtist', cover: '', src: 'cos', desc: '3 albums'),
      ];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: [
              for (final it in items)
                SizedBox(
                  width: 160,
                  height: 210,
                  child: MediaCard(item: it, src: 'cos', videoRatio: false),
                ),
            ],
          ),
        ),
      ));
      await tester.pump();
      expect(find.byType(DirectoryCard), findsNWidgets(3));
      final imgs = tester.widgetList<RouteImage>(find.byType(RouteImage)).toList();
      expect(imgs.length, 2, reason: '两个有 cover 的目录卡渲染封面，无 cover 不渲染');
      expect(imgs.map((e) => e.url).any((u) => u.contains('/files/mediahub/cos/covers/foo.jpg')), isTrue);
      expect(imgs.map((e) => e.url).any((u) => u.contains('/files/mediahub/cos/covers/gravure.jpg')), isTrue);
      expect(find.text('FooArtist'), findsOneWidget);
      expect(find.text('Gravure'), findsOneWidget);
      expect(find.text('BarArtist'), findsOneWidget);
    });
  });

  group('图集详情统一滚动自动加载', () {
    testWidgets('非 cpt（mhxs）详情滚到底自动加载下一批，至少 2 批，无手动按钮', (tester) async {
      _setPhone(tester);
      final imgs = [for (var i = 0; i < 50; i++) 'https://cdn.test/$i.jpg'];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          return _json({'id': 'm1', 'title': '漫画图集', 'imgs': imgs, 'playable': false});
        }
        if (req.url.path == '/api/agg/filters') return _json({});
        if (req.url.path == '/api/agg/list') return _json({'items': const [], 'has_more': false});
        return _json({});
      });
      final mhxs = sources.firstWhere((s) => s.key == 'mhxs');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: mhxs,
            item: const MediaItem(id: 'm1', title: '漫画图集', cover: '', src: 'mhxs', type: 'image'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.byKey(const ValueKey('detail-img-19')), findsOneWidget);
        expect(find.byKey(const ValueKey('detail-img-20')), findsNothing, reason: '首批 20 张');
        expect(find.textContaining('继续展开更多图片'), findsNothing, reason: '不再用手动按钮');

        await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byKey(const ValueKey('detail-img-39')), findsOneWidget, reason: '滚动到底自动加载第二批');
        expect(find.byKey(const ValueKey('detail-img-40')), findsNothing, reason: '分批加载不是一次性全载');

        await tester.drag(find.byType(ListView).first, const Offset(0, -4000));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byKey(const ValueKey('detail-img-49')), findsOneWidget, reason: '继续滚动加载第三批');
        expect(find.byKey(const ValueKey('detail-img-progress')), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('图集图片占位 widget', () {
    testWidgets('DetailPage 图集网格加载中显示统一占位；失败占位显示破图图标', (tester) async {
      _setPhone(tester);
      final imgs = [for (var i = 0; i < 4; i++) 'https://cdn.test/p$i.jpg'];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/detail') {
          return _json({'id': 'p1', 'title': '占位图集', 'imgs': imgs, 'playable': false});
        }
        return _json({});
      });
      final mhxs = sources.firstWhere((s) => s.key == 'mhxs');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(
            source: mhxs,
            item: const MediaItem(id: 'p1', title: '占位图集', cover: '', src: 'mhxs', type: 'image'),
          ),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(find.byType(ImgPlaceholder), findsWidgets, reason: '图集网格必须有占位 widget');
      }, () => client);

      await tester.pumpWidget(const MaterialApp(
        home: Center(
          child: SizedBox(width: 80, height: 80, child: ImgPlaceholder.failed()),
        ),
      ));
      await tester.pump();
      expect(find.byIcon(Icons.image_not_supported_outlined), findsOneWidget);

      await tester.pumpWidget(const MaterialApp(
        home: Center(
          child: SizedBox(width: 80, height: 80, child: ImgPlaceholder.loading()),
        ),
      ));
      await tester.pump();
      expect(find.byType(CupertinoActivityIndicator), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('GalleryDetailPage 本地图集网格有统一占位 widget', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        if (req.url.path == '/api/gal/list') {
          return _json([
            {'id': '9', 'name': '本地图集', 'count': 3},
          ]);
        }
        if (req.url.path == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: GalleryDetailPage(gid: 9, name: '本地图集', count: 3),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(ImgPlaceholder), findsWidgets, reason: '本地图集网格用统一占位');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('GalleryDetailPage count 自强与空态', () {
    testWidgets('count=0 拉 galList 找到真实 count 刷新；旧 gid 映射到新 gid 也兼容', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        if (req.url.path == '/api/gal/list') {
          return _json([
            {'id': '188', 'name': '新图集', 'count': 4, 'old_id': '88'},
          ]);
        }
        if (req.url.path == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: GalleryDetailPage(gid: 88, name: '旧图集', count: 0),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('4 张图'), findsOneWidget, reason: '旧 gid 经 galList old_id 命中新条目拿到 count');
        expect(find.byType(Image), findsNWidgets(4));
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('count 为旧值时按 galList 刷新', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        if (req.url.path == '/api/gal/list') {
          return _json([
            {'id': '77', 'name': '图集B', 'count': 6},
          ]);
        }
        if (req.url.path == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: GalleryDetailPage(gid: 77, name: '图集B', count: 2),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('6 张图'), findsOneWidget);
        expect(find.byType(Image), findsNWidgets(6));
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('count 仍为 0 且无视频时显示空态提示，不显示 0 张图', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        if (req.url.path == '/api/gal/list') return _json([]);
        if (req.url.path == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(
          home: GalleryDetailPage(gid: 404, name: '被删图集', count: 0),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('图集不存在或已移动'), findsOneWidget);
        expect(find.text('0 张图'), findsNothing);
        expect(find.byType(Image), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
