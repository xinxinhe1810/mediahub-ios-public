import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/models/local_dir.dart';
import 'package:mediahub_app/services/source_cats.dart';

Map<String, dynamic> _src(String key, String group, List<String> tabs) => {
      'key': key,
      'name': key,
      'group': group,
      'actions': ['筛选', '收藏', '我的'],
      'tabs': [for (final t in tabs) {'key': t, 'label': t}],
    };

http.Response _json(Object? body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v5.1 后台 nav 配置在 iOS 生效', () {
    test('过滤 hidden_nav/hidden_groups，按 group_order/item_order 排序，tabs 排序与隐藏，本地去掉 inc', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/ui') {
          return _json({
            'sources': [
              _src('tx', '视频类', ['rec', 'home', 'tag', 'actor', 'inc']),
              _src('dy', '视频类', ['rec', 'rank']),
              _src('hg', '短剧类', ['rec', 'rank']),
              _src('hjw', '帖子类', ['video', 'image']),
              _src('local', '本地', ['rec', 'all', 'inc']),
            ],
          });
        }
        if (req.url.path == '/api/nav/config') {
          return _json({
            'ok': true,
            'config': {
              'tabs': {
                'tx': ['tag', 'home', 'inc'],
              },
              'hidden_tabs': {
                'tx': ['inc'],
              },
              'hidden_nav': ['dy'],
              'hidden_groups': ['帖子类'],
              'group_order': ['短剧类', '视频类', '本地'],
              'item_order': {
                '视频类': ['tx', 'dy'],
                '短剧类': ['hg'],
              },
              'cats': {},
            },
          });
        }
        return _json({});
      });

      final list = await http.runWithClient(() => MediaHubApi.instance.fetchUiSources(), () => client);
      expect(list.map((s) => s.key).toList(), ['hg', 'tx', 'local'], reason: '按分组顺序、隐藏 dy/hjw');
      final tx = list.firstWhere((s) => s.key == 'tx');
      expect(tx.tabs.map((t) => t.key).toList(), ['tag', 'home', 'rec', 'actor'], reason: 'tabs 按配置排序，inc 被隐藏，未列出的排后');
      final local = list.firstWhere((s) => s.key == 'local');
      expect(local.tabs.map((t) => t.key).toList(), ['rec', 'all'], reason: '本地移除无效的最近入库 tab');
    });

    test('同组内按 item_order 排序，未列出的保持原顺序排后', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/ui') {
          return _json({
            'sources': [
              _src('a', '视频类', ['rec']),
              _src('b', '视频类', ['rec']),
              _src('c', '视频类', ['rec']),
            ],
          });
        }
        if (req.url.path == '/api/nav/config') {
          return _json({
            'config': {
              'item_order': {
                '视频类': ['c', 'a'],
              },
            },
          });
        }
        return _json({});
      });
      final list = await http.runWithClient(() => MediaHubApi.instance.fetchUiSources(), () => client);
      expect(list.map((s) => s.key).toList(), ['c', 'a', 'b']);
    });

    test('/api/nav/config 失败时退回原行为不报错', () async {
      final client = MockClient((req) async {
        if (req.url.path == '/api/s/ui') {
          return _json({
            'sources': [
              _src('tx', '视频类', ['home', 'tag']),
              _src('dy', '视频类', ['rec', 'rank']),
            ],
          });
        }
        if (req.url.path == '/api/nav/config') return http.Response('err', 500);
        return _json({});
      });
      final list = await http.runWithClient(() => MediaHubApi.instance.fetchUiSources(), () => client);
      expect(list.map((s) => s.key).toList(), ['tx', 'dy']);
      expect(list.first.tabs.map((t) => t.key).toList(), ['home', 'tag']);
    });

    test('本地目录应用 nav cats 顺序/隐藏', () {
      const dirs = [
        LocalDir(cat: 'av/a', n: 1, name: 'A'),
        LocalDir(cat: 'av/b', n: 2, name: 'B'),
        LocalDir(cat: 'av/c', n: 3, name: 'C'),
      ];
      final out = SourceCats.applyNavDirs(dirs, ['C', 'A'], {'B'});
      expect(out.map((d) => d.cat).toList(), ['av/c', 'av/a']);
    });

    test('nav cats 解析顺序/隐藏', () {
      final cfg = {
        'cats': {
          'tx/tag': {
            'order': ['人妻', '熟女'],
            'hidden': ['熟女'],
          },
        },
      };
      expect(SourceCats.parseNavCats(cfg, 'tx', 'tag'), ['人妻']);
      expect(SourceCats.parseNavHidden(cfg, 'tx', 'tag'), {'熟女'});
    });
  });
}
