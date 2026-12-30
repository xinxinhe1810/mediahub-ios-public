import 'package:flutter_test/flutter_test.dart';

import 'package:mediahub_app/api/mediahub_api.dart';
import 'package:mediahub_app/data/sources.dart';
import 'package:mediahub_app/models/models.dart';

void main() {
  test('source catalog has expected core sources', () {
    expect(sources.any((s) => s.key == 'av321'), true);
    expect(sources.any((s) => s.key == 'dy'), true);
    expect(sources.any((s) => s.key == '98t'), true);
    expect(sources.any((s) => s.key == 'local'), true);
  });

  test('video sources use 16:9 and image/thread use 3:4', () {
    final av = sources.firstWhere((s) => s.key == 'av321');
    final dy = sources.firstWhere((s) => s.key == 'dy');
    final gal = sources.firstWhere((s) => s.key == 'mhxs');
    expect(av.isVideoRatio, true);
    expect(dy.isVideoRatio, true);
    expect(gal.isVideoRatio, false);
  });

  test('MediaDetail parses imgs and episodes', () {
    final d = MediaDetail.fromJson({
      'id': '1',
      'title': 't',
      'cover': '/c.jpg',
      'desc': 'd',
      'imgs': ['/a.jpg', 'https://x/b.jpg'],
      'eps': [
        {'ep': 1, 'id': 'e1', 'title': '第1集'},
        {'ep': 2, 'id': 'e2', 'title': '第2集'},
      ],
      'tags': ['tag1', 'tag2'],
      'playable': true,
    });
    expect(d.imgs.length, 2);
    expect(d.eps.length, 2);
    expect(d.tags.length, 2);
    expect(d.playable, true);
  });

  test('playUrl routes local to ls/play and others to m3u8', () {
    expect(MediaHubApi.playUrl('local', '12'), contains('/api/ls/play?id=12'));
    expect(MediaHubApi.playUrl('dsd', '5896-1-1', ep: 2), contains('/api/s/m3u8?src=dsd&id=5896-1-1&ep=2'));
  });

  test('MediaItem badges keep status tags', () {
    const downloading = MediaItem(id: '1', title: 'x', cover: '', dl: 3);
    const following = MediaItem(id: '2', title: 'x', cover: '', follow: true, caption: true);
    const washable = MediaItem(id: '3', title: 'x', cover: '', washable: true);
    expect(downloading.badges, contains('下载中'));
    expect(following.badges, containsAll(['追更中', '图文']));
    expect(washable.badges, contains('可洗版'));
  });
}
