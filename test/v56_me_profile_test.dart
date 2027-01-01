import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/screens/detail_page.dart';
import 'package:mediahub_app/screens/me_page.dart';
import 'package:mediahub_app/screens/profile_page.dart';
import 'package:mediahub_app/services/playback_settings.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/state/server_config.dart';
import 'package:mediahub_app/screens/board98_page.dart';
import 'package:mediahub_app/screens/author_gallery_pages.dart';

http.Response _json(dynamic body, [int code = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      code,
      headers: {'content-type': 'application/json'},
    );

void _setPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(375, 812);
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
    ServerConfig.headers = {};
    ServerConfig.name = 'MediaHub';
    MediaHubApi.extraHeaders = const {};
    MediaHubApi.baseUrl = 'http://127.0.0.1:8890';
  });

  tearDown(() {
    DetailPage.debugWarmHook = null;
  });

  group('v5.6 P0 设置页导入 token/headers', () {
    testWidgets('导入含 token 的配置 → 测试连接带头 → 保存后 ServerConfig/MediaHubApi/SharedPreferences 均含 Authorization', (tester) async {
      _setPhone(tester);
      final captured = <Map<String, String>>[];
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/ui') {
          captured.add({for (final e in req.headers.entries) e.key.toLowerCase(): e.value});
          return _json({'sources': []});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: ServerSettingsPage()));
        await tester.pump(const Duration(milliseconds: 50));
        final fields = find.byType(TextField);
        await tester.enterText(
          fields.at(2),
          '{"name":"带令牌","baseUrl":"http://token.example:8890/","token":"secret-abc","headers":{"X-Client":"ios"}}',
        );
        await tester.tap(find.text('导入配置'));
        await tester.pumpAndSettle();
        expect(find.textContaining('含请求头'), findsOneWidget);
        expect(find.textContaining('Authorization'), findsOneWidget);

        await tester.tap(find.text('测试连接'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(captured, isNotEmpty);
        expect(captured.last['authorization'], 'Bearer secret-abc', reason: '_test 必须带导入的 Authorization');
        expect(captured.last['x-client'], 'ios', reason: '_test 必须带 headers');

        await tester.tap(find.text('保存并应用'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      }, () => client);

      expect(ServerConfig.headers['Authorization'], 'Bearer secret-abc');
      expect(ServerConfig.headers['X-Client'], 'ios');
      expect(MediaHubApi.extraHeaders['Authorization'], 'Bearer secret-abc');
      expect(MediaHubApi.extraHeaders['X-Client'], 'ios');
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString('mh_server_headers') ?? '';
      expect(raw, contains('Authorization'));
      expect(raw, contains('Bearer secret-abc'));
      expect(raw, contains('X-Client'));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 P0 我的 → 喜欢 路由与失败态', () {
    Widget meApp() => const MaterialApp(home: MePage());

    testWidgets('url=/t98/456 且 src/id 为空：进 Thread98Page，返回后刷新列表', (tester) async {
      _setPhone(tester);
      var listHits = 0;
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          listHits++;
          return _json({
            'total': 1,
            'items': [
              {'id': '', 'src': '', 'title': '空源帖子', 'url': '/t98/456', 'cover': ''},
            ],
          });
        }
        if (p == '/api/98t/thread') {
          return _json({'tid': req.url.queryParameters['tid'], 'title': '帖子', 'imgs': [], 'videos': [], 'magnets': []});
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(meApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(listHits, 1);
        await tester.tap(find.text('空源帖子'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(Thread98Page), findsOneWidget);
        expect(tester.widget<Thread98Page>(find.byType(Thread98Page)).tid, '456');

        Navigator.of(tester.element(find.byType(Thread98Page))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        expect(listHits, greaterThanOrEqualTo(2), reason: '返回后必须刷新喜欢列表');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('url=/gal/9：进 GalleryDetailPage', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          return _json({
            'total': 1,
            'items': [
              {'id': '9', 'src': '', 'title': '图集条目', 'url': '/gal/9', 'cover': ''},
            ],
          });
        }
        if (p == '/api/gal/list') return _json([{'id': 9, 'name': '图集9', 'count': 3}]);
        if (p == '/api/gal/videos') return _json([]);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(meApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.tap(find.text('图集条目'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(GalleryDetailPage), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('url=/v/tx/v1?ep=3：进 DetailPage 且 initialEp=3', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/taste/list') {
          return _json({
            'total': 1,
            'items': [
              {'id': 'v1', 'src': 'tx', 'title': '带集数视频', 'url': '/v/tx/v1?ep=3', 'cover': ''},
            ],
          });
        }
        if (p == '/api/s/detail') {
          return _json({
            'id': 'v1',
            'title': '带集数视频',
            'playable': true,
            'eps': [
              {'ep': 1, 'id': 'e1'},
              {'ep': 2, 'id': 'e2'},
              {'ep': 3, 'id': 'e3'},
            ],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(meApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.tap(find.text('带集数视频'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byType(DetailPage), findsOneWidget);
        expect(tester.widget<DetailPage>(find.byType(DetailPage)).initialEp, 3);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('请求失败显示失败 + 重试，不伪装空态；重试成功后恢复', (tester) async {
      _setPhone(tester);
      var fail = true;
      final client = MockClient((req) async {
        if (req.url.path == '/api/taste/list') {
          if (fail) throw Exception('boom');
          return _json({
            'total': 1,
            'items': [
              {'id': '1', 'src': 'tx', 'title': '失败后恢复', 'cover': ''},
            ],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(meApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('还没有喜欢的内容'), findsNothing, reason: '失败不得伪装成空态');
        expect(find.text('加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);

        fail = false;
        await tester.tap(find.text('重试'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('失败后恢复'), findsOneWidget);
        expect(find.text('加载失败，请稍后重试'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
