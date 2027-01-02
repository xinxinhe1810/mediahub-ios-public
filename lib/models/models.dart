import '../services/reason_text.dart';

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

/// 服务端下发的角标：slot 为 tl/bl/br，tone 为主题色名（brand|accent|info|danger|success|gold|dark|white），
/// priority 越大越优先展示。
class Badge {
  final String text;
  final String tone;
  final String slot;
  final int priority;

  const Badge({
    this.text = '',
    this.tone = '',
    this.slot = 'tl',
    this.priority = 0,
  });

  factory Badge.fromJson(Map<String, dynamic> j) => Badge(
        text: '${j['text'] ?? ''}'.trim(),
        tone: '${j['tone'] ?? ''}'.trim().toLowerCase(),
        slot: _normalizeSlot('${j['slot'] ?? ''}'),
        priority: int.tryParse('${j['priority'] ?? 0}') ?? 0,
      );

  static String _normalizeSlot(String s) {
    switch (s.trim().toLowerCase()) {
      case 'tl':
        return 'tl';
      case 'bl':
        return 'bl';
      case 'br':
        return 'br';
      default:
        return 'tl';
    }
  }

  /// 解析 badges 数组；忽略空文案，兼容纯字符串数组（按默认 tl/dark/0 处理）。
  static List<Badge> listFromJson(dynamic raw) {
    final out = <Badge>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          final b = Badge.fromJson(e.cast<String, dynamic>());
          if (b.text.isNotEmpty) out.add(b);
        } else if (e is String && e.trim().isNotEmpty) {
          out.add(Badge(text: e.trim()));
        }
      }
    }
    return out;
  }
}

/// 按 priority 降序排序（同优先级保持输入顺序）。
List<Badge> sortBadgesByPriority(List<Badge> badges) {
  final indexed = <MapEntry<int, Badge>>[];
  for (var i = 0; i < badges.length; i++) {
    final b = badges[i];
    if (b.text.trim().isEmpty) continue;
    indexed.add(MapEntry(i, b));
  }
  indexed.sort((a, b) {
    final p = b.value.priority.compareTo(a.value.priority);
    if (p != 0) return p;
    return a.key.compareTo(b.key);
  });
  return [for (final e in indexed) e.value];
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
  /// 服务端下发的 VIP 标记（列表卡片只渲染，不在客户端按源猜）
  final bool vip;
  /// 图文源列表条目计数（后端整数 imgs/videos，0 或缺失不显示 tag）
  final int imgs;
  final int videos;
  /// 服务端下发的角标（含 slot/tone/priority）；为空时回退本地推导 badges。
  final List<Badge> serverBadges;
  /// 服务端下发的右上角数量标（N图 / N视频），客户端只渲染不判断。
  final List<String> counts;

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
    this.vip = false,
    this.imgs = 0,
    this.videos = 0,
    this.serverBadges = const [],
    this.counts = const [],
  });

  static int _countOf(dynamic v) {
    if (v is num) return v.round();
    if (v is String) return int.tryParse(v.trim()) ?? 0;
    if (v is List) return v.length;
    return 0;
  }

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
      vip: j['vip'] == true || j['vip'] == 1 || j['paid'] == true || j['paid'] == 1 ||
          '${j['locked'] ?? ''}'.trim().toLowerCase() == 'vip',
      imgs: _countOf(j['imgs']),
      videos: _countOf(j['videos']),
      serverBadges: Badge.listFromJson(j['badges']),
      counts: (j['counts'] is List) ? (j['counts'] as List).whereType<String>().toList() : const [],
    );
  }

  List<String> get badges {
    if (serverBadges.isNotEmpty) {
      return sortBadgesByPriority(serverBadges).take(3).map((b) => b.text).toList();
    }
    final list = <String>[];
    if (vip) list.add('VIP');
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
  /// 源站/线路给出的单集播放标识（如 cpt 的视频 uuid、图集 media 的 epid）。
  final String epid;
  /// 单集封面（如 cos 的 poster），无则回退到详情页封面。
  final String cover;
  /// 帖子内嵌视频（如 caoliu 的 media.kind=video、soul 的 play_url/video_url）的原始直链：
  /// 这类地址不走 /api/s/m3u8（服务端未声明 play 能力会 404），播放器直接用该地址。
  final String directUrl;
  const Episode({
    required this.id,
    required this.ep,
    required this.title,
    this.epid = '',
    this.cover = '',
    this.directUrl = '',
  });
  factory Episode.fromJson(Map<String, dynamic> j) => Episode(
        id: '${j['id'] ?? j['ep'] ?? ''}',
        ep: int.tryParse('${j['ep'] ?? 0}') ?? 0,
        title: '${j['title'] ?? ''}',
        epid: '${j['epid'] ?? j['ep_id'] ?? ''}'.trim(),
        cover: '${j['cover'] ?? j['poster'] ?? ''}'.trim(),
        directUrl: _directVideoUrl(j),
      );

  /// media 条目里的内嵌视频直链：play_url / video_url 优先，其次 http(s) 的视频文件 url。
  static String _directVideoUrl(Map<String, dynamic> j) {
    for (final k in const ['play_url', 'video_url']) {
      final v = '${j[k] ?? ''}'.trim();
      if (v.startsWith('http://') || v.startsWith('https://')) return v;
    }
    final u = '${j['url'] ?? ''}'.trim();
    if ((u.startsWith('http://') || u.startsWith('https://')) &&
        RegExp(r'\.(m3u8|mp4|m4v|mov|webm|mkv|flv|ts)(\?|$)', caseSensitive: false).hasMatch(u)) {
      return u;
    }
    return '';
  }

  /// 单集播放标识的统一推导规则（详情页与 PlayerPage 切集共用）：
  /// 1. 手动线路/线路 id 优先（与服务端 lines 语义一致）；
  /// 2. 单集自带 epid（如 cpt 视频 uuid / 图集 media.epid）；
  /// 3. 兼容旧接口把单集 id 直接当 epid 的源（排除与页面 id 相同的占位值与纯集号）；
  /// 返回空串表示不带 epid（让服务端按 ep 序号解析）。
  String playEpid({String lineId = '', String pageId = ''}) {
    if (lineId.trim().isNotEmpty) return lineId.trim();
    if (epid.trim().isNotEmpty) return epid.trim();
    final i = id.trim();
    if (i.isEmpty || i == pageId || i == '$ep') return '';
    return i;
  }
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

  /// 服务端下发的角标（详情页扁平展示，忽略 slot）。
  final List<Badge> badges;

  /// v4.4 AV 详情：演员 / 片商 / 分类（旧接口/其它源不返回时为空）。
  final String actor;
  final String studio;
  final String cls;

  /// 不可看状态（与 Web Detail.vue 对齐）：
  /// locked 可能为 true 或 'login'/'vip'/'pay'，lockedKind 保存字符串形态（true 时为 'true'）。
  final bool locked;
  final String lockedKind;
  final String lockedReason;
  final bool offline;
  final String offlineReason;
  final bool transient;
  final String notice;
  final String unplayableReason;
  final bool paid;

  /// v5.3 失败原因分类（后端 reason：fetching/not_found/timeout/upstream_error/network/parse_error/...）。
  final String reason;
  final bool fetching;
  final bool retryable;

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
    this.badges = const [],
    this.actor = '',
    this.studio = '',
    this.cls = '',
    this.locked = false,
    this.lockedKind = '',
    this.lockedReason = '',
    this.offline = false,
    this.offlineReason = '',
    this.transient = false,
    this.notice = '',
    this.unplayableReason = '',
    this.paid = false,
    this.reason = '',
    this.fetching = false,
    this.retryable = false,
  });

  static bool _truthy(dynamic v) {
    if (v == true) return true;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.trim().toLowerCase();
      return s.isNotEmpty && s != 'false' && s != '0';
    }
    return false;
  }

  /// 付费/锁标记（与 Web paidVideo 一致）。
  bool get paidVideo => paid || locked || unplayableReason == '付费视频';

  /// 锁标记文案（locked_reason 优先）。
  String get lockedLabel {
    if (lockedReason.trim().isNotEmpty) return lockedReason.trim();
    switch (lockedKind.toLowerCase()) {
      case 'login':
        return '源站需登录后查看';
      case 'vip':
        return '需 VIP 查看';
      case 'pay':
        return '付费解锁后可查看';
      default:
        return '付费视频 · 不可播';
    }
  }

  /// 提示条文案：notice 优先，否则按 offline / transient 兜底；无提示返回空串。
  String get noticeText {
    final n = notice.trim();
    if (n.isNotEmpty) return n;
    if (reason.trim().isNotEmpty) {
      final r = reasonNotice(reason);
      if (r.isNotEmpty) return r;
    }
    if (fetching) return '正在从源站抓取，请稍后重试';
    if (offline) return reasonNotice('not_found');
    if (transient) return reasonNotice('upstream_error');
    return '';
  }

  /// 是否处于不可播/不可看状态（此态不预热、不显示预加载 tag、点播放只 toast）。
  bool get blocked => offline || transient || fetching || paidVideo;

  bool get canRetry => retryable || reasonRetryable(reason);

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
    // 图集类详情：多个视频放在 media（kind=='video'）里，接口 eps 为空或只有 1 条时，
    // 把每个 video 当作一集（ep 1..N），详情页与 PlayerPage 都能切。
    final mediaVideos = <Map<String, dynamic>>[];
    if (j['media'] is List) {
      for (final m in (j['media'] as List)) {
        if (m is Map && '${m['kind'] ?? ''}' == 'video') {
          mediaVideos.add(m.cast<String, dynamic>());
        }
      }
    }
    if (mediaVideos.isNotEmpty && (eps.isEmpty || (eps.length == 1 && mediaVideos.length > 1))) {
      eps.clear();
      for (var i = 0; i < mediaVideos.length; i++) {
        final m = mediaVideos[i];
        final title = '${m['title'] ?? m['name'] ?? m['link_title'] ?? ''}'.trim();
        final epidRaw = '${m['epid'] ?? m['vid'] ?? m['id'] ?? ''}'.trim();
        final url = '${m['url'] ?? ''}'.trim();
        final epId = epidRaw.isNotEmpty ? epidRaw : (url.isNotEmpty ? url : '${i + 1}');
        final cover = '${m['cover'] ?? m['poster'] ?? m['thumb'] ?? ''}'.trim();
        eps.add(Episode(
          id: epId,
          ep: i + 1,
          title: title.isNotEmpty ? title : '视频 ${i + 1}',
          epid: epidRaw.isNotEmpty ? epidRaw : url,
          cover: cover,
          directUrl: Episode._directVideoUrl(m),
        ));
      }
    }
    // 部分源（如 tx 糖心）详情只给 m3u8/local、不给 eps：只要可播放且确有播放地址，
    // 就构造默认单集 ep=1（播放/选集/连播都按 ep=1 走），否则选集区为空、播放器切集失效。
    final hasPlayAddr = '${j['m3u8'] ?? ''}'.trim().isNotEmpty || j['local'] == true;
    if (eps.isEmpty && j['playable'] != false && hasPlayAddr) {
      eps.add(const Episode(id: '1', ep: 1, title: '第 1 集'));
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
      badges: Badge.listFromJson(j['badges']),
      actor: '${j['actor'] ?? ''}'.trim(),
      studio: '${j['studio'] ?? ''}'.trim(),
      cls: '${j['cls'] ?? ''}'.trim(),
      locked: _truthy(j['locked']),
      lockedKind: j['locked'] is String ? (j['locked'] as String).trim() : (_truthy(j['locked']) ? 'true' : ''),
      lockedReason: '${j['locked_reason'] ?? ''}'.trim(),
      offline: _truthy(j['offline']),
      offlineReason: '${j['offline_reason'] ?? ''}'.trim(),
      transient: _truthy(j['transient']),
      notice: '${j['notice'] ?? ''}'.trim(),
      unplayableReason: '${j['unplayable_reason'] ?? ''}'.trim(),
      paid: _truthy(j['paid']),
      reason: '${j['reason'] ?? ''}'.trim(),
      fetching: _truthy(j['fetching']),
      retryable: _truthy(j['retryable']),
    );
  }
}

class ListResult {
  final List<MediaItem> items;
  final bool hasMore;
  /// 失败原因分类（空 = 正常；fetching/not_found/timeout/upstream_error/network/...）。
  final String reason;
  final String notice;
  final bool fetching;
  final bool retryable;
  const ListResult(this.items, this.hasMore,
      {this.reason = '', this.notice = '', this.fetching = false, this.retryable = false});

  String get noticeText => noticeForReason(reason, notice: notice);
  bool get canRetry => retryable || reasonRetryable(reason);
}


extension MediaItemSrc on MediaItem {
  MediaItem withSrc(String newSrc) => MediaItem(
    id: id, title: title, cover: cover, src: newSrc, type: type, author: author, desc: desc,
    eps: eps, score: score, caption: caption, duration: duration, downloaded: downloaded,
    follow: follow, washable: washable, wash: wash, dl: dl, sub: sub, date: date, kind: kind, route: route, vip: vip,
    imgs: imgs, videos: videos, serverBadges: serverBadges, counts: counts,
  );
}
