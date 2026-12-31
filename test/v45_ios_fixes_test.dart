import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/kind_items_page.dart';
import 'package:mediahub_app/screens/me_page.dart';
import 'package:mediahub_app/screens/more_pages.dart';

http.Response _json(dynamic body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

const _jobsFixture = [
  {
    'title': '测试剧',
    'vid': 'v1',
    'src': 'tx',
    'done': 1,
    'failed': 1,
    'total': 2,
    'eps': [
      {'id': 11, 'ep': 1, 'status': 'done', 'msg': ''},
      {'id': 12, 'ep': 2, 'status': 'failed', 'msg': 'boom'},
    ],
  }
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MediaHubApi.clearDetailCache();
  });

  group('v4.5 我的关注点击进作者页', () {
    testWidgets('hjw 关注行点进作者聚合页，带 src/authorId/name', (tester) async {
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') {
          return _json([
            {'src': 'hjw', 'aid': 'a1', 'name': '海角作者', 'enabled': 1}
          ]);
        }
        if (p == '/api/taste/list') return _json({'items': [], 'total': 0});
        if (p == '/api/s/list') return _json({'items': [], 'has_more': false});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('关注'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('海角作者 ›'), findsOneWidget);
        await tester.tap(find.text('海角作者 ›'));
        await tester.pumpAndSettle();
        final page = tester.widget<AuthorPage>(find.byType(AuthorPage));
        expect(page.src, 'hjw');
        expect(page.authorId, 'a1');
        expect(page.name, '海角作者');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('其它源关注行走通用 sAuthor 聚合（无 authorId）', (tester) async {
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/follow/author/list') {
          return _json([
            {'src': 'tx', 'aid': 'u9', 'name': '糖心作者', 'enabled': 1}
          ]);
        }
        if (p == '/api/taste/list') return _json({'items': [], 'total': 0});
        if (p == '/api/s/author') return _json({'items': [], 'has_more': false});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('关注'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text('糖心作者 ›'));
        await tester.pumpAndSettle();
        final page = tester.widget<AuthorPage>(find.byType(AuthorPage));
        expect(page.src, 'tx');
        expect(page.name, '糖心作者');
        expect(page.authorId, '');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.5 下载记录展开分集详情', () {
    testWidgets('我的 → 下载 tab：点击行展开/收起，展示每集状态与失败重试', (tester) async {
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') return _json({'items': [], 'total': 0});
        if (p == '/api/jobs') return _json(_jobsFixture);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: MePage()));
        await tester.pump();
        await tester.tap(find.text('下载'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('测试剧'), findsOneWidget);
        expect(find.text('第 1 集'), findsNothing);

        // 点标题（行内文字）也能切换，不被行内子控件吞掉
        await tester.tap(find.text('测试剧'));
        await tester.pump();
        expect(find.text('第 1 集'), findsOneWidget);
        expect(find.text('第 2 集'), findsOneWidget);
        expect(find.text('已完成'), findsOneWidget);
        expect(find.text('失败'), findsAtLeastNWidgets(1));
        expect(find.text('重试'), findsOneWidget);

        await tester.tap(find.text('测试剧'));
        await tester.pump();
        expect(find.text('第 1 集'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('更多 → 下载记录 JobsPage：展开/收起 toggle 正常', (tester) async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/jobs') return _json(_jobsFixture);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: JobsPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('第 1 集'), findsNothing);
        await tester.tap(find.text('测试剧'));
        await tester.pump();
        expect(find.text('第 1 集'), findsOneWidget);
        expect(find.text('重试失败集'), findsOneWidget);
        await tester.tap(find.text('测试剧'));
        await tester.pump();
        expect(find.text('第 1 集'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('v4.5 AV 详情聚合 chips 与相似推荐', () {
    MockClient avClient({List<Map<String, dynamic>> related = const []}) {
      return MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/s/detail') {
          return _json({
            'title': 'AV 测试片',
            'desc': '简介',
            'cover': '',
            'playable': true,
            'actor': '三上',
            'studio': 'S1',
            'cls': '无码',
            'tags': ['剧情'],
            'eps': [
              {'ep': 1, 'id': '101'}
            ],
          });
        }
        if (p == '/api/av/related') return _json({'items': related});
        if (p == '/api/av/list' || p == '/api/s/list') {
          return _json([
            {'id': '202', 'title': '演员作品', 'cover': ''}
          ]);
        }
        if (p == '/api/s/m3u8') {
          return _json({
            'url': 'https://example.test/a.m3u8',
            'route': 'local',
            'expires_at': DateTime.now().millisecondsSinceEpoch + 300000,
          });
        }
        if (p == '/api/sub/list' || p == '/api/follow/author/list') return _json([]);
        if (p == '/api/taste/state') return _json({});
        if (p == '/api/s/done_eps') return _json({'eps': []});
        return _json({});
      });
    }

    testWidgets('展示演员/片商/分类 chips，点击进 kind 聚合页', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final av = sources.firstWhere((s) => s.key == 'av');
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: av, item: const MediaItem(id: '101', title: 'AV 测试片', cover: '', src: 'av')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('演员 · 三上'), findsOneWidget);
        expect(find.text('片商 · S1'), findsOneWidget);
        expect(find.text('分类 · 无码'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('av-chip-actor')));
        await tester.pumpAndSettle();
        final page = tester.widget<KindItemsPage>(find.byType(KindItemsPage));
        expect(page.src, 'av');
        expect(page.kind, 'actor/三上');
        expect(find.text('演员作品'), findsOneWidget);
      }, () => avClient());
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('相似推荐：有数据展示，空数据隐藏', (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final av = sources.firstWhere((s) => s.key == 'av');

      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: av, item: const MediaItem(id: '101', title: 'AV 测试片', cover: '', src: 'av')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('相似推荐'), findsOneWidget);
        expect(find.text('相关推荐'), findsNothing);
        expect(find.text('相似作品'), findsOneWidget);
      }, () => avClient(related: [
            {'id': '303', 'title': '相似作品', 'cover': '', 'src': 'av'}
          ]));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));

      MediaHubApi.clearDetailCache();
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          home: DetailPage(source: av, item: const MediaItem(id: '101', title: 'AV 测试片', cover: '', src: 'av')),
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.text('相似推荐'), findsNothing);
      }, () => avClient());
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
