import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/screens/profile_page.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/widgets/privacy_eye.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Privacy.enabled.value = false;
  });

  testWidgets('隐私蒙眼按钮：点一下开启、再点关闭', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: PrivacyEyeButton())));
    expect(Privacy.enabled.value, false);
    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(Privacy.enabled.value, true);
    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(Privacy.enabled.value, false);
  });

  testWidgets('服务端配置页：导入 HGhub 风格 JSON 后回填地址', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ServerSettingsPage()));
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    await tester.enterText(fields.at(2), '{"name":"测试","baseUrl":"http://mh.example:8890/"}');
    await tester.tap(find.text('导入配置'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已解析配置：http://mh.example:8890'), findsOneWidget);
    expect(find.text('http://mh.example:8890'), findsWidgets);
  });

  testWidgets('服务端配置页：渲染名称/地址/配置三个输入框', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ServerSettingsPage()));
    expect(find.text('服务端配置'), findsOneWidget);
    expect(find.text('服务端名称'), findsOneWidget);
    expect(find.text('服务端地址'), findsOneWidget);
    expect(find.text('配置链接 / JSON（HGhub 风格）'), findsOneWidget);
    expect(find.text('测试连接'), findsOneWidget);
    expect(find.text('保存并应用'), findsOneWidget);
  });
}
