import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/models/models.dart';
import 'package:mediahub_app/services/disk_image_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final base = MediaHubApi.baseUrl.replaceAll(RegExp(r'/+$'), '');

  group('v5.1 coverUrl 统一规则', () {
    test('tx/dy 按 id 现取；/app/ 旧路径当空', () {
      expect(
        MediaHubApi.coverUrl('tx', const MediaItem(id: 'v1', title: 't', cover: '/app/covers/a.jpg')),
        '$base/api/tx/cover?id=v1&w=400',
      );
      expect(
        MediaHubApi.coverUrl('dy', {'id': 'a b', 'cover': ''}),
        '$base/api/dy/cover?id=a%20b',
      );
      expect(MediaHubApi.coverUrl('hv', const MediaItem(id: 'x', title: 't', cover: '/app/covers/a.jpg')), '');
    });

    test('占位图当空：hjw 用本地首图，其它源返回空', () {
      expect(
        MediaHubApi.coverUrl('hjw', const MediaItem(id: 'p2', title: 't', cover: '')),
        '$base/api/hjw/limg?id=p2&i=0',
      );
      expect(
        MediaHubApi.coverUrl('hjw', const MediaItem(id: 'p2', title: 't', cover: 'https://cdn.test/social-default.jpg')),
        '$base/api/hjw/limg?id=p2&i=0',
      );
      expect(
        MediaHubApi.coverUrl('hg', const MediaItem(id: 'p3', title: 't', cover: '/static/placeholder.svg')),
        '',
      );
    });

    test('内网绝对 /api/ 地址剥成站内路径；站内 /api/s/img、/api/img 缺 w 补 w', () {
      expect(
        MediaHubApi.coverUrl('tx', {'cover': 'http://192.168.5.10:8890/api/s/img?u=https%3A%2F%2Fa.jpg', 'id': ''}),
        '$base/api/s/img?u=https%3A%2F%2Fa.jpg&w=400',
      );
      expect(
        MediaHubApi.coverUrl('tx', {'cover': 'http://192.168.5.10:8890/api/img?u=a.jpg&w=200', 'id': ''}),
        '$base/api/img?u=a.jpg&w=200',
      );
      expect(
        MediaHubApi.coverUrl('tx', {'cover': '/api/s/img?u=a.jpg', 'id': ''}),
        '$base/api/s/img?u=a.jpg&w=400',
      );
      expect(
        MediaHubApi.coverUrl('tx', {'cover': '/api/s/img?u=a.jpg', 'id': ''}, w: 300),
        '$base/api/s/img?u=a.jpg&w=300',
      );
      expect(
        MediaHubApi.coverUrl('tx', {'cover': '/api/covers/x.jpg', 'id': ''}),
        '$base/api/covers/x.jpg',
      );
    });

    test('av/local/gal 直接返回；其他源外链包 /api/img', () {
      expect(
        MediaHubApi.coverUrl('av', {'cover': '/api/av/img?p=%2Fa.jpg', 'id': '1'}),
        '$base/api/av/img?p=%2Fa.jpg',
      );
      expect(
        MediaHubApi.coverUrl('local', {'cover': '/api/ls/poster?id=1', 'id': '1'}),
        '$base/api/ls/poster?id=1',
      );
      expect(
        MediaHubApi.coverUrl('gal', {'cover': 'https://cdn.test/g.jpg', 'id': '1'}),
        'https://cdn.test/g.jpg',
      );
      expect(
        MediaHubApi.coverUrl('hg', {'cover': 'https://cdn.test/a.jpg', 'id': 'v9'}, w: 320),
        '$base/api/img?src=hg&u=https%3A%2F%2Fcdn.test%2Fa.jpg&w=320',
      );
    });
  });

  group('v5.1 图片磁盘缓存魔数自愈', () {
    late Directory dir;
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4]);

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mh_v51_img_');
      DiskImageCache.dirOverride = dir.path;
    });

    tearDown(() {
      DiskImageCache.resetForTest();
      try { dir.deleteSync(recursive: true); } catch (_) {}
    });

    test('魔数识别 JPEG/PNG/GIF/WEBP，非法字节拒绝', () {
      expect(DiskImageCache.isValidImageBytes(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0])), isTrue);
      expect(DiskImageCache.isValidImageBytes(png), isTrue);
      expect(DiskImageCache.isValidImageBytes(Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])), isTrue);
      expect(DiskImageCache.isValidImageBytes(Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
      ])), isTrue);
      expect(DiskImageCache.isValidImageBytes(Uint8List.fromList('GARBAGE'.codeUnits)), isFalse);
      expect(DiskImageCache.isValidImageBytes(Uint8List.fromList('<html>'.codeUnits)), isFalse);
    });

    test('put 拒绝垃圾字节；get 读到垃圾字节返回 null 且文件被删', () async {
      await DiskImageCache.put('tx', 'https://cdn.test/bad.jpg', Uint8List.fromList('GARBAGE'.codeUnits), w: 400);
      expect(await DiskImageCache.get('tx', 'https://cdn.test/bad.jpg', w: 400), isNull, reason: '垃圾字节不落盘');

      // 直接往磁盘写坏缓存（模拟旧版本/错误页缓存）
      final f = File('${dir.path}/${DiskImageCache.keyOf('tx', 'https://cdn.test/broken.jpg', 400)}.img');
      await f.writeAsBytes(Uint8List.fromList('NOT AN IMAGE'.codeUnits));
      expect(await f.exists(), isTrue);
      expect(await DiskImageCache.get('tx', 'https://cdn.test/broken.jpg', w: 400), isNull);
      expect(await f.exists(), isFalse, reason: '非法缓存文件被删除');
    });

    test('坏缓存自动重下恢复；垃圾下载响应不落盘并返回 null', () async {
      final f = File('${dir.path}/${DiskImageCache.keyOf('tx', 'https://cdn.test/recover.jpg', 400)}.img');
      await f.writeAsBytes(Uint8List.fromList('BAD'.codeUnits));
      var hits = 0;
      final good = MockClient((req) async {
        hits++;
        return http.Response.bytes(png, 200);
      });
      final bytes = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/recover.jpg', w: 400, client: good);
      expect(bytes, isNotNull);
      expect(hits, 1, reason: '坏缓存当 miss 重新下载一次');
      expect(await DiskImageCache.get('tx', 'https://cdn.test/recover.jpg', w: 400), isNotNull, reason: '重下后恢复缓存');

      // 再次 bypass 重下
      final again = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/recover.jpg',
          w: 400, client: good, bypassCache: true);
      expect(again, isNotNull);
      expect(hits, 2, reason: 'bypassCache 绕过磁盘重新下载');

      final badClient = MockClient((_) async => http.Response.bytes(Uint8List.fromList('<html>error</html>'.codeUnits), 200));
      final bad = await DiskImageCache.getOrFetch('tx', 'https://cdn.test/html.jpg', w: 400, client: badClient);
      expect(bad, isNull, reason: '非法下载内容不返回、不落盘');
      expect(await DiskImageCache.get('tx', 'https://cdn.test/html.jpg', w: 400), isNull);
    });
  });
}
