import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mediahub_app/screens/more_pages.dart';

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('v5.1 洗版状态/来源文案映射', () {
    expect(washStatusText('pending'), '待洗版');
    expect(washStatusText('downloading'), '洗版中');
    expect(washStatusText('done'), '已洗版');
    expect(washSrcTag('mt'), '馒头');
    expect(washSrcTag('98'), '98堂');
    expect(washSrcTag(''), '');
    expect(washProgressValue('pending', 0), 0);
    expect(washProgressValue('downloading', 42), closeTo(.42, 0.001));
    expect(washProgressValue('done', 0), 1);
  });

  testWidgets('v5.1 洗版记录：封面预览 + 来源 tag + 进度条，无「详情」按钮', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = MockClient((req) async {
      if (req.url.path == '/api/av/washlist') {
        return _json({
          'items': [
            {
              'id': 1,
              'code': 'ABC-001',
              'actor': '演员甲',
              'status': 'downloading',
              'src': 'mt',
              'cover': '',
              'pct': 42.5,
            },
            {
              'id': 2,
              'code': 'DEF-002',
              'actor': '演员乙',
              'status': 'done',
              'src': '98',
              'cover': '',
              'pct': 100,
            },
            {
              'id': 3,
              'code': 'GHI-003',
              'actor': '演员丙',
              'status': 'pending',
              'src': '',
              'cover': '',
              'pct': 0,
            },
          ],
        });
      }
      return _json({});
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: WashPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.text('ABC-001 · 演员甲'), findsOneWidget);
      expect(find.text('DEF-002 · 演员乙'), findsOneWidget);
      expect(find.text('详情'), findsNothing, reason: 'v5.1 去掉详情按钮');
      expect(find.text('洗版'), findsNWidgets(3), reason: '保留洗版按钮');
      expect(find.byType(LinearProgressIndicator), findsNWidgets(3));
      expect(find.text('馒头'), findsOneWidget);
      expect(find.text('98堂'), findsOneWidget);
      expect(find.text('洗版中'), findsOneWidget);
      expect(find.text('已洗版'), findsOneWidget);
      expect(find.text('待洗版'), findsOneWidget);
      expect(find.text('42.5%'), findsOneWidget);
      expect(find.text('0%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      final p1 = tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('wash-progress-1')));
      final p2 = tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('wash-progress-2')));
      final p3 = tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('wash-progress-3')));
      expect(p1.value, closeTo(.425, 0.001));
      expect(p2.value, 1);
      expect(p3.value, 0);
      expect(find.byKey(const ValueKey('wash-row-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('wash-src-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('wash-row-3')).evaluate().isEmpty, isFalse);
      expect(find.byKey(const ValueKey('wash-src-3')), findsNothing, reason: '空 src 不显示 tag');
    }, () => client);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
