class TabDef {
  final String key;
  final String label;
  const TabDef(this.key, this.label);
}

class SourceDef {
  final String key;
  final String name;
  final String group;
  final String desc;
  final String layout;
  final String ratio; // video | image | thread
  final List<String> actions;
  final List<TabDef> tabs;
  const SourceDef({
    required this.key,
    required this.name,
    required this.group,
    required this.desc,
    required this.layout,
    required this.ratio,
    required this.actions,
    required this.tabs,
  });

  String get defaultTab {
    for (final t in tabs) {
      if (t.key != 'inc') return t.key;
    }
    return tabs.isEmpty ? 'rec' : tabs.first.key;
  }

  bool get isVideoRatio => ratio == 'video';
  bool get isThreadLayout => layout == 'forum';
}

class MediaItem {
  final String id;
  final String title;
  final String cover;
  final String src;
  final String type;
  final String author;
  final String desc;
  final int eps;
  final String score;
  final bool caption;
  final String duration;
  final bool downloaded;
  final bool follow;
  final bool washable;
  final int wash;
  final int dl;
  final String sub;
  final String date;
  final String kind;
  final String route;

  const MediaItem({
    required this.id,
    required this.title,
    required this.cover,
    this.src = '',
    this.type = '',
    this.author = '',
    this.desc = '',
    this.eps = 0,
    this.score = '',
    this.caption = false,
    this.duration = '',
    this.downloaded = false,
    this.follow = false,
    this.washable = false,
    this.wash = 0,
    this.dl = 0,
    this.sub = '',
    this.date = '',
    this.kind = '',
    this.route = '',
  });

  factory MediaItem.fromJson(Map<String, dynamic> j) {
    return MediaItem(
      id: '${j['id'] ?? j['vid'] ?? ''}',
      title: '${j['title'] ?? j['name'] ?? ''}',
      cover: '${j['cover'] ?? j['pic'] ?? ''}',
      src: '${j['src'] ?? ''}',
      type: '${j['type'] ?? ''}',
      author: '${j['author'] ?? j['actor'] ?? ''}',
      desc: '${j['desc'] ?? j['description'] ?? ''}',
      eps: int.tryParse('${j['eps'] ?? 0}') ?? 0,
      score: '${j['score'] ?? ''}',
      caption: j['caption'] == true || j['caption'] == 1,
      duration: '${j['duration'] ?? j['hms'] ?? ''}',
      downloaded: j['downloaded'] == true,
      follow: j['following'] == true || j['follow'] == true,
      washable: j['washable'] == true,
      wash: int.tryParse('${j['wash'] ?? 0}') ?? 0,
      dl: int.tryParse('${j['dl'] ?? 0}') ?? 0,
      sub: '${j['sub'] ?? ''}',
      date: '${j['date'] ?? ''}',
      kind: '${j['kind'] ?? ''}',
      route: '${j['route'] ?? ''}',
    );
  }

  List<String> get badges {
    final list = <String>[];
    if (dl > 0) {
      list.add('下载中');
    } else if (downloaded) {
      list.add('已入库');
    } else if (type == 'video') {
      list.add('可播放');
    }
    if (follow) list.add('追更中');
    if (wash > 0 && wash < 100) list.add('洗版中');
    if (wash == 100) list.add('已洗版');
    if (washable && wash == 0) list.add('可洗版');
    if (caption) list.add('图文');
    return list.take(3).toList();
  }

  String get corner {
    if (eps > 1) return '共 $eps 集';
    if (duration.isNotEmpty) return duration;
    return '';
  }
}

class Episode {
  final String id;
  final int ep;
  final String title;
  const Episode({required this.id, required this.ep, required this.title});
  factory Episode.fromJson(Map<String, dynamic> j) => Episode(
        id: '${j['id'] ?? j['ep'] ?? ''}',
        ep: int.tryParse('${j['ep'] ?? 0}') ?? 0,
        title: '${j['title'] ?? ''}',
      );
}

class MediaDetail {
  final String id;
  final String title;
  final String desc;
  final String cover;
  final String sourceUrl;
  final List<String> tags;
  final List<Episode> eps;
  final List<MediaItem> related;
  final List<String> imgs;
  final List<Map<String, String>> imgsMeta;
  final bool playable;
  final String author;
  final String authorId;
  final List<Map<String, String>> lines;
  final String error;
  /// v4.2 归档状态（state/verified/required/missing/archiveId）；旧接口不返回时为空。
  final Map<String, dynamic> archive;

  /// v4.4 AV 详情：演员 / 片商 / 分类（旧接口/其它源不返回时为空）。
  final String actor;
  final String studio;
  final String cls;

  const MediaDetail({
    required this.id,
    required this.title,
    required this.desc,
    required this.cover,
    required this.sourceUrl,
    required this.tags,
    required this.eps,
    required this.related,
    this.imgs = const [],
    this.imgsMeta = const [],
    required this.playable,
    required this.author,
    this.authorId = '',
    this.lines = const [],
    this.error = '',
    this.archive = const {},
    this.actor = '',
    this.studio = '',
    this.cls = '',
  });

  factory MediaDetail.fromJson(Map<String, dynamic> j) {
    final tags = <String>[];
    if (j['tags'] is List) {
      for (final t in (j['tags'] as List)) {
        if ('$t'.trim().isNotEmpty) tags.add('$t');
      }
    }
    final eps = <Episode>[];
    if (j['eps'] is List) {
      for (final e in (j['eps'] as List)) {
        if (e is Map) eps.add(Episode.fromJson(e.cast<String, dynamic>()));
      }
    }
    final rel = <MediaItem>[];
    if (j['related'] is List) {
      for (final e in (j['related'] as List)) {
        if (e is Map) rel.add(MediaItem.fromJson(e.cast<String, dynamic>()));
      }
    }
    final imgs = <String>[];
    if (j['imgs'] is List) {
      for (final e in (j['imgs'] as List)) {
        if ('$e'.trim().isNotEmpty) imgs.add('$e');
      }
    }
    final imgsMeta = <Map<String, String>>[];
    if (j['imgs_meta'] is List) {
      for (final m in (j['imgs_meta'] as List)) {
        if (m is Map) {
          imgsMeta.add({
            'vid': '${m['vid'] ?? ''}',
            'link': '${m['link'] ?? ''}',
            'title': '${m['title'] ?? m['link_title'] ?? ''}',
            'label': '${m['label'] ?? m['link_label'] ?? ''}',
          });
        } else {
          imgsMeta.add(const {});
        }
      }
    }
    final lines = <Map<String, String>>[];
    if (j['lines'] is List) {
      for (final l in (j['lines'] as List)) {
        if (l is Map) {
          final id = '${l['id'] ?? ''}';
          if (id.isNotEmpty) lines.add({'name': '${l['name'] ?? '线路'}', 'id': id});
        }
      }
    }
    return MediaDetail(
      id: '${j['id'] ?? j['vid'] ?? j['tid'] ?? ''}',
      title: '${j['title'] ?? ''}',
      desc: '${j['desc'] ?? ''}',
      cover: '${j['cover'] ?? ''}',
      sourceUrl: '${j['source_url'] ?? ''}',
      tags: tags,
      eps: eps,
      related: rel,
      imgs: imgs,
      imgsMeta: imgsMeta,
      playable: j['playable'] != false,
      author: '${j['author'] ?? ''}',
      authorId: '${j['author_id'] ?? ''}',
      lines: lines,
      error: '${j['error'] ?? ''}',
      archive: j['archive'] is Map
          ? (j['archive'] as Map).map((k, v) => MapEntry('$k', v))
          : const {},
      actor: '${j['actor'] ?? ''}'.trim(),
      studio: '${j['studio'] ?? ''}'.trim(),
      cls: '${j['cls'] ?? ''}'.trim(),
    );
  }
}

class ListResult {
  final List<MediaItem> items;
  final bool hasMore;
  const ListResult(this.items, this.hasMore);
}


extension MediaItemSrc on MediaItem {
  MediaItem withSrc(String newSrc) => MediaItem(
    id: id, title: title, cover: cover, src: newSrc, type: type, author: author, desc: desc,
    eps: eps, score: score, caption: caption, duration: duration, downloaded: downloaded,
    follow: follow, washable: washable, wash: wash, dl: dl, sub: sub, date: date, kind: kind, route: route,
  );
}
