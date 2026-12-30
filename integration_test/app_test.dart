import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/main.dart';
import 'package:mediahub_app/state/privacy.dart';
import 'package:mediahub_app/widgets/privacy_eye.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 轻量端到端回归：iOS Simulator / 真机 / flutter test 均可跑。
/// App 内起一个本地 mock HTTP 服务（不依赖家里 NAS，也不把地址写进仓库），
/// 覆盖 5 Tab 导航、全站视频聚合、我的页、隐私蒙眼按钮。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;

  Future<void> handle(HttpRequest req) async {
    final path = req.uri.path;
    Object? body;
    int status = 200;
    if (path == '/api/s/ui') {
      body = {
        'sources': [
          {
            'key': 'tx',
            'name': '糖心',
            'group': '视频类',
            'layout': 'poster',
            'ratio': 'video',
            'tabs': [
              {'key': 'rec', 'label': '推荐'}
            ],
          }
        ],
        'groups': ['视频类'],
      };
    } else if (path == '/api/rec/feed') {
      body = {
        'page': 1,
        'size': 20,
        'items': [
          {'src': 'tx', 'id': '1', 'title': 'Mock 推荐视频', 'cover': '', 'sub': '糖心'},
          {'src': 'tx', 'id': '2', 'title': 'Mock 推荐视频二', 'cover': '', 'sub': '糖心'},
        ],
      };
    } else if (path == '/api/agg/list') {
      final kind = req.uri.queryParameters['kind'];
      body = {
        'kind': kind,
        'page': 1,
        'size': 24,
        'items': [
          {'src': 'tx', 'id': '10', 'title': 'Mock 聚合-$kind', 'cover': '', 'sub': '糖心'},
        ],
        'has_more': false,
      };
    } else if (path == '/api/taste/list') {
      body = {'total': 0, 'items': []};
    } else if (path == '/api/sub/list' || path == '/api/follow/author/list' || path == '/api/jobs') {
      body = [];
    } else if (path == '/api/s/detail' || path == '/api/s/m3u8') {
      status = 404;
      body = {'ok': false, 'error': 'mock disabled'};
    } else if (path.startsWith('/images/')) {
      status = 404;
      body = '';
    } else {
      body = {'ok': true};
    }
    req.response.statusCode = status;
    if (body is String) {
      req.response.write(body);
    } else if (body is List || body is Map) {
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(body));
    }
    await req.response.close();
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Privacy.load();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handle);
    MediaHubApi.baseUrl = 'http://127.0.0.1:${server.port}';
    MediaHubApi.extraHeaders = const {};
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  testWidgets('全局 5 Tab、聚合页、我的页和隐私按钮冒烟', (tester) async {
    await tester.pumpWidget(const MediaHubApp());
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // 底部 5 个主 Tab
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('视频'), findsOneWidget);
    expect(find.text('图文'), findsOneWidget);
    expect(find.text('帖子'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);

    // 推荐流 mock 内容
    expect(find.text('Mock 推荐视频'), findsOneWidget);

    // 切到视频聚合
    await tester.tap(find.text('视频'));
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.text('全站视频'), findsOneWidget);
    expect(find.text('Mock 聚合-video'), findsOneWidget);

    // 切到我的
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle(const Duration(seconds: 1));
    expect(find.text('喜欢、追更、关注、下载都在这里'), findsOneWidget);

    // 右上角隐私蒙眼按钮：点一下开启、再点关闭
    final eye = find.byType(PrivacyEyeButton);
    expect(eye, findsWidgets);
    final before = Privacy.enabled.value;
    await tester.tap(eye.first);
    await tester.pump();
    expect(Privacy.enabled.value, !before);
    await tester.tap(eye.first);
    await tester.pump();
    expect(Privacy.enabled.value, before);
  });
}
