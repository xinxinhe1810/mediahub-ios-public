import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/screens/kind_items_page.dart';
import 'package:mediahub_app/screens/source_workspace.dart';
import 'package:mediahub_app/services/ui_layout.dart';
import 'package:mediahub_app/widgets/dir_card.dart';
import 'package:mediahub_app/widgets/route_image.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UiLayout.resetForTest();
  });

  testWidgets('v5.1 目录条目 t:/a: 渲染目录卡（无封面裂图），点击路由带 c=name', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final calls = <Map<String, String>>[];
    final client = MockClient((req) async {
      if (req.url.path == '/api/s/list') {
        final q = Map<String, String>.from(req.url.queryParameters);
        if (q['kind'] == 'tags') {
          return _json({
            'items': [
              {'id': 't:gravure', 'title': 'Gravure', 'cover': '', 'desc': '4724 albums', 'sub': true, 'src': 'cos'},
              {'id': 'a:foo', 'title': 'FooArtist', 'cover': '', 'desc': '12 albums', 'sub': true, 'src': 'cos'},
            ],
            'has_more': false,
          });
        }
        calls.add(q);
        if (q['src'] == 'cos' && q['kind'] == 'rec') return _json({'items': const [], 'has_more': false});
        return _json({
          'items': [
            {'id': 'v1', 'title': '普通视频', 'cover': '', 'src': 'cos'},
          ],
          'has_more': false,
        });
      }
      return _json({});
    });
    final cos = sources.firstWhere((s) => s.key == 'cos');
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: SourceWorkspace(source: cos, onOpenSwitcher: () {})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      // 推荐模式不显示顶部分类条：先切列表再选「标签」tab
      await tester.tap(find.byKey(const ValueKey('source-bottom-tab-list')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byKey(const ValueKey('source-top-tab-tags')));
      await tester.pumpAndSettle();
      expect(find.byType(DirectoryCard), findsNWidgets(2), reason: 't:/a: 渲染为目录卡');
      expect(find.byKey(const ValueKey('dir-card-t:gravure')), findsOneWidget);
      expect(find.byKey(const ValueKey('dir-card-a:foo')), findsOneWidget);
      expect(find.text('Gravure'), findsOneWidget);
      expect(find.text('4724 albums'), findsOneWidget);
      expect(find.byType(RouteImage), findsNothing, reason: '目录卡不渲染封面，无裂图');

      // 点 t: → tag 分类列表，带 c=name
      await tester.tap(find.byKey(const ValueKey('dir-card-t:gravure')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(KindItemsPage), findsOneWidget);
      expect(calls.last['src'], 'cos');
      expect(calls.last['kind'], 'tag');
      expect(calls.last['c'], 'gravure');
      expect(calls.last['id'], 'gravure');

      Navigator.of(tester.element(find.byType(KindItemsPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      // 点 a: → artist 分类列表，带 c=name
      await tester.tap(find.byKey(const ValueKey('dir-card-a:foo')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(KindItemsPage), findsOneWidget);
      expect(calls.last['kind'], 'artist');
      expect(calls.last['c'], 'foo');
      expect(calls.last['id'], 'foo');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
