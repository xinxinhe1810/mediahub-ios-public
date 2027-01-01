import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/screens/agg_search_page.dart';
import 'package:mediahub_app/screens/search_page.dart';
import 'package:mediahub_app/services/ui_layout.dart';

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
    UiLayout.resetForTest();
  });

  group('v5.6 SearchPage', () {
    testWidgets('初始空态；搜索无结果显示空结果文案', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/search/sources') {
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心'},
            ],
          });
        }
        if (p == '/api/s/search') return _json({'items': const []});
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('输入关键词开始搜索'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '不存在关键词');
        await tester.pump();
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('没搜到（源站可能限流，过会儿再试或换个源）'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('单源搜索失败显示「搜索失败：...」', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/search/sources') {
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心'},
            ],
          });
        }
        if (p == '/api/s/search') return _json({'error': 'boom'}, 500);
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        // 切到单源，避免 all 模式并发搜索时逐源吞掉异常
        await tester.tap(find.text('糖心'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), '关键词');
        await tester.pump();
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.textContaining('搜索失败'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('连续搜索竞态：旧请求晚返回不覆盖新结果', (tester) async {
      _setPhone(tester);
      final gate = Completer<void>();
      final queries = <String>[];
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/search/sources') {
          return _json({
            'sources': [
              {'key': 'tx', 'name': '糖心'},
            ],
          });
        }
        if (p == '/api/ui/layout') return _json({});
        if (p == '/api/s/search') {
          final q = req.url.queryParameters['q'] ?? '';
          queries.add(q);
          if (q == '旧词') {
            await gate.future;
            return _json({
              'items': [
                {'id': 'old1', 'title': '旧结果', 'src': 'tx', 'cover': ''},
              ],
            });
          }
          return _json({
            'items': [
              {'id': 'new1', 'title': '新结果', 'src': 'tx', 'cover': ''},
            ],
          });
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.enterText(find.byType(TextField), '旧词');
        await tester.pump();
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(queries, ['旧词']);

        // 旧请求未返回时立刻发起第二次搜索
        await tester.enterText(find.byType(TextField), '新词');
        await tester.pump();
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('新结果'), findsOneWidget);
        expect(find.text('旧结果'), findsNothing);

        // 旧请求随后返回 → 应被序号丢弃
        gate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('新结果'), findsOneWidget, reason: '新结果保留');
        expect(find.text('旧结果'), findsNothing, reason: '旧请求晚返回不得覆盖新结果');
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('v5.6 AggSearchPage 错误态', () {
    testWidgets('bridge/start 返回 error 时展示错误文案并恢复可搜索', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/bridge/sources') {
          return _json({
            'plugins': [
              {'key': 'p1', 'name': '插件源一', 'enabled': true},
            ],
            'native': [],
          });
        }
        if (p == '/api/bridge/start') return _json({'error': '没有可用源'});
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggSearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(find.text('已选 1 个源'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '关键词');
        await tester.pump();
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.text('没有可用源'), findsOneWidget);
        expect(find.text('搜索'), findsOneWidget, reason: '错误后按钮恢复可点');
        expect(find.text('搜索中'), findsNothing);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('bridge/start 请求异常显示「搜索失败：...」', (tester) async {
      _setPhone(tester);
      final client = MockClient((req) async {
        final p = req.url.path;
        if (p == '/api/bridge/sources') return _json({'plugins': [], 'native': []});
        if (p == '/api/bridge/start') return _json({'error': 'boom'}, 500);
        if (p == '/api/ui/layout') return _json({});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: AggSearchPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.enterText(find.byType(TextField), '关键词');
        await tester.pump();
        await tester.tap(find.text('搜索'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.textContaining('搜索失败'), findsOneWidget);
        expect(find.text('搜索'), findsOneWidget);
      }, () => client);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
