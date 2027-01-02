import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' hide Badge;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../player/local_hls_proxy.dart';
import '../services/route_prefs.dart';
import '../services/reason_text.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../services/image_decode.dart';
import '../services/last_route.dart';
import '../services/playback_settings.dart';
import '../theme/tokens.dart';
import '../widgets/confirm_unlike.dart';
import '../widgets/archive_status_bar.dart';
import '../widgets/img_placeholder.dart';
import '../widgets/media_card.dart';
import '../widgets/route_image.dart';
import '../navigation/transitions.dart';
import '../widgets/privacy_eye.dart';
import 'author_gallery_pages.dart';
import 'image_viewer_page.dart';
import 'kind_items_page.dart';
import 'tags_pages.dart';
import 'player_page.dart';

class DetailPage extends StatefulWidget {
  final SourceDef source;
  final MediaItem item;

  /// 从收藏/历史等带 ?ep=N 入口进来时定位到该集（<=0 用默认第 1 集）。
  final int initialEp;
  const DetailPage({super.key, required this.source, required this.item, this.initialEp = 0});

  /// 测试注入：替换首片预热实现（用于控制「预加载中 → 就绪」tag 状态变化时机）。
  static Future<void> Function(PlayInfo info)? debugWarmHook;

  /// 下一个逻辑集号（按 eps 顺序，无下一集返回 null）——与播放器连播判定共用。
  static int? nextEpAfter(List<Episode> eps, int cur) {
    for (var i = 0; i < eps.length; i++) {
      final no = eps[i].ep > 0 ? eps[i].ep : i + 1;
      if (no == cur) {
        if (i + 1 >= eps.length) return null;
        final next = eps[i + 1];
        return next.ep > 0 ? next.ep : i + 2;
      }
    }
    return null;
  }

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  bool _epOpen = false;
  int _imgWindow = 20; // 长帖按批展开防 shrinkWrap 一次性解码百图 OOM，绝不用 +N 遮挡
  /// 每批加载张数：cpt 保留原有 24 张节奏，其它图集源每批 20 张。
  int get _imgBatch => widget.source.key == 'cpt' ? 24 : 20;
  final ScrollController _scroll = ScrollController();
  bool _imgAutoBusy = false;
  MediaDetail? _detail;
  List<MediaItem> _related = const [];
  bool _loading = true;
  bool _error = false;
  bool _autoRetried = false;
  Timer? _autoRetryTimer;

  Set<int> _doneEps = {};
  int _curEp = 1; // 详情页当前选集，仅用于高亮；播放统一进 PlayerPage 竖屏全屏
  int? _pendingInitialEp; // 等详情返回后按 initialEp 定位（收藏/历史 ?ep=N）
  String? _verdict;
  bool _tasteBusy = false;
  bool _subbed = false;
  bool _dlBusy = false;
  bool _subBusy = false;
  bool _followAuthor = false;
  bool _followBusy = false;
  int _lineIdx = 0;

  // v4.6: 进入详情即预加载（playInfo + 首片/首两片），视频区右下角临时 tag
  _PreloadTagState _preloadState = _PreloadTagState.hidden;
  Timer? _preloadReadyTimer;
  Timer? _preloadFadeTimer;
  int _preloadGen = 0;

  /// 详情接口有些源（dy/hv/av/local/插件源）不回 id，必须回退到列表条目 id。
  String get _vid {
    final x = _detail;
    return (x != null && x.id.isNotEmpty) ? x.id : widget.item.id;
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialEp > 0) {
      _curEp = widget.initialEp;
      _pendingInitialEp = widget.initialEp;
    }
    _scroll.addListener(_onScroll);
    _imgWindow = widget.source.key == 'cpt' ? 24 : 20;
    _load();
  }

  @override
  void dispose() {
    _preloadGen++;
    _preloadReadyTimer?.cancel();
    _preloadFadeTimer?.cancel();
    _autoRetryTimer?.cancel();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  /// 图集详情（cpt/mhxs/cos/cg/pxb 等）：滚动距底 300px 自动分批展开下一批（保留分批渲染）。
  void _onScroll() {
    final d = _detail;
    if (d == null || d.imgs.isEmpty || _imgWindow >= d.imgs.length) return;
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 300 && !_imgAutoBusy) {
      _imgAutoBusy = true;
      setState(() => _imgWindow = (_imgWindow + _imgBatch).clamp(0, d.imgs.length));
      WidgetsBinding.instance.addPostFrameCallback((_) => _imgAutoBusy = false);
    }
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = false;
    });
    try {
      final d = await MediaHubApi.instance.detail(widget.source.key, widget.item.id, refresh: force);
      if (!mounted) return;
      // v5.0: 同源上次成功线路：b 的线路列表有同名 line（code/name/id）时直接选中该线路。
      if (d.lines.length > 1) {
        try {
          final last = await LastRouteStore.get(widget.source.key);
          if (last != null && last.line.isNotEmpty) {
            final idx = LastRouteStore.matchLineIndex(d.lines, last.line);
            if (idx != null) _lineIdx = idx;
          }
        } catch (_) {}
      }
      if (!mounted) return;
      // 收藏/历史带 ?ep=N：详情返回后若该集存在就定位到它，否则回退第 1 集。
      if (_pendingInitialEp != null) {
        final want = _pendingInitialEp!;
        final exists = d.eps.any((e) => (e.ep > 0 ? e.ep : 1) == want);
        _curEp = exists ? want : 1;
        _pendingInitialEp = null;
      }
      setState(() {
        _detail = d;
        _loading = false;
        _error = d.title.isEmpty && d.imgs.isEmpty && d.eps.isEmpty;
      });
      // 抓取中（后台仍在回源）：4 秒后自动重试一次，避免用户盯着空页；只重试一次防循环。
      if (d.fetching && !_autoRetried) {
        _autoRetried = true;
        _autoRetryTimer?.cancel();
        _autoRetryTimer = Timer(const Duration(seconds: 4), () {
          if (mounted) _load(force: true);
        });
      }
      if (_error) return;
      // 观看记录：详情打开成功即上报（fire-and-forget，失败静默）
      unawaited(MediaHubApi.instance.historyAdd(
        src: widget.source.key,
        id: _vid,
        title: d.title.isNotEmpty ? d.title : widget.item.title,
        cover: d.cover.isNotEmpty ? d.cover : widget.item.cover,
        ep: _curEp,
        kind: d.imgs.isNotEmpty && !d.playable ? 'image' : 'video',
      ));
      // v4.6: 可播放内容进页即解析 playInfo + 预热首片/首两片，并展示临时 tag；
      // 图集/图文/帖子不发无效播放请求、不显示 tag；下架/不可达/付费锁定态同样不预热
      if (d.playable && !d.blocked) {
        unawaited(_preloadVideo(d));
      } else {
        _resetPreloadTag();
        if (mounted) setState(() {});
      }
      MediaHubApi.instance.tasteState(widget.source.key, _vid).then((v) {
        if (mounted) setState(() => _verdict = v);
      });
      MediaHubApi.instance.isSubbed(widget.source.key, _vid).then((v) {
        if (mounted) setState(() => _subbed = v);
      });
      MediaHubApi.instance.doneEps(widget.source.key, _vid, d.title).then((v) {
        if (mounted && v.isNotEmpty) setState(() => _doneEps = v);
      });
      if (d.related.isEmpty) {
        if (widget.source.key == 'av') {
          MediaHubApi.instance.avRelated(_vid).then((rows) {
            if (mounted && rows.isNotEmpty) setState(() => _related = rows);
          });
        } else {
          MediaHubApi.instance.sRelated(widget.source.key, _vid).then((rows) {
            if (mounted && rows.isNotEmpty) setState(() => _related = rows);
          });
        }
      }
      if (d.author.isNotEmpty) {
        MediaHubApi.instance.followList().then((rows) {
          final aid = d.authorId.isNotEmpty ? d.authorId : d.author;
          final on = rows.any((r) => '${r['src']}' == widget.source.key && ('${r['aid']}' == aid || '${r['name']}' == d.author));
          if (mounted) setState(() => _followAuthor = on);
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = true;
      });
    }
  }

  /// 当前集的播放标识（与 PlayerPage 同一条推导规则：线路 > 单集 epid > 单集 id）。
  String _epidFor(MediaDetail d, int ep, String lineId) {
    final e = _episodeFor(d, ep);
    if (e != null) return e.playEpid(lineId: lineId, pageId: _vid);
    return lineId;
  }

  Episode? _episodeFor(MediaDetail d, int ep) {
    for (var i = 0; i < d.eps.length; i++) {
      final e = d.eps[i];
      final no = e.ep > 0 ? e.ep : i + 1;
      if (no == ep) return e;
    }
    return null;
  }

  Future<void> _play({int ep = 1}) async {
    final d = _detail;
    if (d == null) return;
    if (d.offline || d.transient || d.fetching) {
      _toast(d.noticeText.isNotEmpty ? d.noticeText : '这条内容当前不可播放，请稍后重试');
      return;
    }
    if (d.paidVideo) {
      _toast('${d.lockedLabel}，当前不可播');
      return;
    }
    if (!d.playable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这条内容暂不可播放'), behavior: SnackBarBehavior.floating),
      );
      return;
    }
    final targetEp = ep > 0 ? ep : 1;
    final line = d.lines.isNotEmpty ? d.lines[_lineIdx.clamp(0, d.lines.length - 1)] : const <String, String>{};
    final lineId = line['id'] ?? '';
    // 帖子/图集 media 里内嵌的 http(s) 视频（caoliu 等）：直连播放，不走 /api/s/m3u8。
    final directUrl = _episodeFor(d, targetEp)?.directUrl.trim() ?? '';
    // v5.1: 命中内存 playInfo 缓存时直接把 url/headers/route 交给播放器（即播分支），
    // 不再进解析态；未命中仍由 PlayerPage 页内解析。
    final manual = RoutePrefs.videoSync(widget.source.key);
    final epidNow = _epidFor(d, targetEp, lineId);
    final cached = directUrl.isNotEmpty
        ? null
        : MediaHubApi.cachedPlayInfo(
            widget.source.key,
            _vid,
            ep: targetEp,
            epid: epidNow.isEmpty ? null : epidNow,
            forceProxy: manual == 'proxy',
            forceDirect: manual == 'direct',
            forceClient: manual == 'client',
          );
    // 点播放：隐藏临时 tag，播放器直接复用已缓存的 playInfo / 已预热的首片缓存
    _preloadReadyTimer?.cancel();
    _preloadFadeTimer?.cancel();
    setState(() {
      _curEp = targetEp;
      if (_preloadState != _PreloadTagState.hidden) _preloadState = _PreloadTagState.hidden;
    });
    // v4.4: 立即 push 播放器（loading 骨架在播放器内展示），解析 playInfo 交给 PlayerPage，
    // 不再 await 完再跳转，避免点播放 1~2 秒无反馈。解析失败在播放器内重试/换线路。
    final res = await Navigator.of(context).push<dynamic>(fadeScaleRoute(PlayerPage(
      url: directUrl.isNotEmpty ? directUrl : (cached?.url ?? ''),
      headers: directUrl.isNotEmpty ? const {} : (cached?.headers ?? const {}),
      title: d.title,
      sourceName: widget.source.name,
      src: widget.source.key,
      id: _vid,
      epid: lineId,
      lineId: lineId,
      lineKey: LastRouteStore.lineKey(line),
      cover: d.cover.isNotEmpty ? d.cover : widget.item.cover,
      route: directUrl.isNotEmpty ? 'direct' : (cached?.route ?? RoutePrefs.videoSync(widget.source.key) ?? 'proxy'),
      initialEp: targetEp,
      episodes: d.eps,
      doneEps: _doneEps,
    )));
    if (!mounted) return;
    // v4.3: 记住播放器里切到的集（_curEp），播完连播开启时自动续播下一集
    var advancedNext = false;
    if (res is Map) {
      final ep = int.tryParse('${res['ep'] ?? ''}') ?? _curEp;
      if (ep != _curEp && mounted) setState(() => _curEp = ep);
      final completed = res['completed'] == true;
      final advanced = res['advanced'] == true;
      if (completed && !advanced && PlaybackSettings.autoNext) {
        await PlaybackSettings.ensureLoaded();
        if (PlaybackSettings.autoNext) {
          final next = DetailPage.nextEpAfter(d.eps, ep);
          if (next != null && mounted) {
            advancedNext = true;
            await _play(ep: next);
          }
        }
      }
    }
    // 从播放器返回后重新预热当前集，保证再进是热的
    if (!advancedNext && mounted) unawaited(_preloadVideo(d));
  }

  /// v4.6: 进详情即预加载 —— 解析 playInfo（与 PlayerPage 同 key：ep/epid/手动线路）并预热首片/首两片。
  Future<void> _preloadVideo(MediaDetail d) async {
    final gen = ++_preloadGen;
    _preloadReadyTimer?.cancel();
    _preloadFadeTimer?.cancel();
    // 内嵌直链视频（caoliu 等）不需要 /api/s/m3u8 解析，也不预热（播放器直接用直链）。
    if ((_episodeFor(d, _curEp)?.directUrl.trim() ?? '').isNotEmpty) {
      _preloadState = _PreloadTagState.hidden;
      return;
    }
    if (mounted) setState(() => _preloadState = _PreloadTagState.loading);
    try {
      final line = d.lines.isNotEmpty ? d.lines[_lineIdx.clamp(0, d.lines.length - 1)] : const <String, String>{};
      final lineId = line['id'] ?? '';
      final lineName = LastRouteStore.lineKey(line);
      final manual = RoutePrefs.videoSync(widget.source.key) ?? await RoutePrefs.manualVideo(widget.source.key);
      final last = manual == null ? await LastRouteStore.get(widget.source.key) : null;
      if (!mounted || gen != _preloadGen) return;
      final info = await MediaHubApi.instance.playInfo(
        widget.source.key,
        _vid,
        ep: _curEp,
        epid: _epidFor(d, _curEp, lineId).isEmpty ? null : _epidFor(d, _curEp, lineId),
        forceProxy: manual == 'proxy',
        forceDirect: manual == 'direct',
        forceClient: manual == 'client',
        preferRoute: manual == null ? last?.route : null,
      );
      if (!mounted || gen != _preloadGen) return;
      // 记住成功线路（含回退后的新赢家）；local 不记录
      unawaited(LastRouteStore.save(widget.source.key, route: info.route, line: lineName));
      final hook = DetailPage.debugWarmHook;
      if (hook != null) {
        await hook(info);
      } else {
        // 复用本地 HLS 代理缓存：m3u8 选子清单并预拉前两片/密钥；直链只做 HEAD 探测
        await LocalHlsProxy.instance.warm(info.url, info.headers);
      }
      if (!mounted || gen != _preloadGen) return;
      setState(() => _preloadState = _PreloadTagState.ready);
      _preloadReadyTimer?.cancel();
      _preloadReadyTimer = Timer(const Duration(milliseconds: 1000), () {
        if (!mounted || gen != _preloadGen) return;
        setState(() => _preloadState = _PreloadTagState.fading);
        _preloadFadeTimer?.cancel();
        _preloadFadeTimer = Timer(const Duration(milliseconds: 320), () {
          if (!mounted || gen != _preloadGen) return;
          setState(() => _preloadState = _PreloadTagState.hidden);
        });
      });
    } catch (_) {
      if (mounted && gen == _preloadGen) {
        setState(() => _preloadState = _PreloadTagState.hidden);
      }
    }
  }

  void _resetPreloadTag() {
    _preloadGen++;
    _preloadReadyTimer?.cancel();
    _preloadFadeTimer?.cancel();
    _preloadState = _PreloadTagState.hidden;
  }

  /// 归档补缺重试成功后静默刷新详情（不显示整页 loading）。
  Future<void> _refreshDetailQuiet() async {
    try {
      final d = await MediaHubApi.instance.detail(widget.source.key, widget.item.id, refresh: true);
      if (mounted && (d.title.isNotEmpty || d.archive.isNotEmpty)) setState(() => _detail = d);
    } catch (_) {}
  }

  /// 轻量 toast（不可播状态点播放/下载时使用，不进播放器）。
  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 1500),
    ));
  }

  /// 提示条：notice / offline / transient，可选重试。
  Widget _noticeBar(String text, {Key? key, bool showRetry = false}) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF6E5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x33F5A623)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded, size: 16, color: Color(0xFFB26A00)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: const TextStyle(color: Color(0xFF8A5300), fontSize: 12, height: 1.4, fontWeight: FontWeight.w500)),
          ),
          if (showRetry) ...[
            const SizedBox(width: 6),
            InkWell(
              key: const ValueKey('detail-notice-retry'),
              onTap: _load,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(8)),
                child: const Text('重试', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 列表页已带下来的摘要信息（标题/封面/作者/简介/评分/日期/时长/集数）先填入详情页占位，
  /// 不等详情接口返回就有完整视觉，减少白屏与布局跳动；接口回来后无缝替换。
  /// 解析失败/源站不可达时同一版式保留预填内容，改为提示条 + 重试按钮。
  Widget _buildPrefill({
    bool loading = true,
    String? coverUrl,
    String? title,
    String? desc,
    String? notice,
    bool showRetry = false,
  }) {
    final it = widget.item;
    final cov = MediaHubApi.coverUrl(widget.source.key, {
      'cover': (coverUrl ?? '').isNotEmpty ? coverUrl! : it.cover,
      'id': it.id,
    });
    final t = (title ?? '').trim().isNotEmpty ? title!.trim() : it.title;
    final ds = (desc ?? '').trim().isNotEmpty ? desc!.trim() : it.desc;
    final metas = <String>[
      if (it.author.isNotEmpty) it.author,
      if (it.score.isNotEmpty) '评分 ${it.score}',
      if (it.date.isNotEmpty) it.date,
      if (it.duration.isNotEmpty) it.duration,
      if (it.eps > 0) '${it.eps} 集',
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 32),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(color: const Color(0xFF153A37)),
                if (cov.isNotEmpty)
                  PrivacyBlur(child: RouteImage(src: widget.source.key, url: cov, fit: BoxFit.cover, errorWidget: const SizedBox.shrink())),
                Container(color: Colors.black.withValues(alpha: .16)),
                if (loading)
                  const Center(
                    child: SizedBox(width: 30, height: 30, child: CupertinoActivityIndicator(radius: 14, color: Colors.white)),
                  )
                else
                  const Center(child: Icon(Icons.play_disabled_rounded, size: 34, color: Colors.white54)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(t.isEmpty ? (loading ? '正在加载详情…' : '详情加载失败') : t,
            style: const TextStyle(color: AppColors.text, fontSize: 17, fontWeight: FontWeight.w700, height: 1.3)),
        if (metas.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final m in metas)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(6)),
                child: Text(m, style: const TextStyle(color: AppColors.text2, fontSize: 12)),
              ),
          ]),
        ],
        if (ds.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(ds,
              maxLines: 4, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.text2, fontSize: 13, height: 1.5)),
        ],
        const SizedBox(height: 14),
        if (loading)
          Row(mainAxisAlignment: MainAxisAlignment.center, children: const [
            SizedBox(width: 16, height: 16, child: CupertinoActivityIndicator(radius: 8)),
            SizedBox(width: 8),
            Text('正在加载详情…', style: TextStyle(color: AppColors.text2, fontSize: 12)),
          ])
        else ...[
          if ((notice ?? '').trim().isNotEmpty) _noticeBar(notice!.trim(), key: const ValueKey('detail-notice'), showRetry: showRetry),
          if (showRetry) ...[
            const SizedBox(height: 12),
            Center(
              child: CupertinoButton.filled(
                key: const ValueKey('detail-retry'),
                onPressed: () => _load(force: true),
                color: AppColors.brand,
                child: const Text('重试'),
              ),
            ),
          ],
        ],
      ],
    );
  }

  /// 解析失败 / 源站不可达：保留列表预填 + 提示条 + 重试，不退化成空页。
  Widget _buildUnavailable(MediaDetail? d) {
    final reason = d?.reason ?? '';
    final msg = noticeForReason(reason,
        notice: d?.noticeText ?? '',
        fallback: '详情加载失败，请返回重试');
    return _buildPrefill(
      loading: false,
      coverUrl: d?.cover ?? '',
      title: d?.title ?? '',
      desc: d?.desc ?? '',
      notice: msg,
      showRetry: d == null || d.canRetry || d.transient || d.fetching,
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    final detailBadges = d == null
        ? const <Badge>[]
        : (d.badges.isNotEmpty ? d.badges : widget.item.serverBadges);
    final cover = MediaHubApi.coverUrl(widget.source.key, {
      'cover': d?.cover.isNotEmpty == true ? d!.cover : widget.item.cover,
      'id': _vid,
    });
    final siteLink = d == null ? '' : (d.sourceUrl.isNotEmpty ? d.sourceUrl : MediaHubApi.siteUrl(widget.source.key, _vid));
    // 纯图集（无视频、未锁定/未下架）：显示「图集 N 张」，不显示播放按钮
    final pureGallery = d != null && d.imgs.isNotEmpty && !d.playable && !d.blocked;
    final canPlay = d != null && d.playable && !d.blocked;
    final allDlEps = d == null ? const <Map<String, dynamic>>[] : _allDlEps(d);
    final allDownloaded = allDlEps.isNotEmpty && allDlEps.every((e) => _doneEps.contains(_epOf(e)));
    return AppStatusBar(
      child: Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          if (cover.isNotEmpty)
            Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity: .20,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                    child: RouteImage(src: widget.source.key, url: cover, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
                  ),
                ),
              ),
            ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [AppColors.bg.withValues(alpha: .70), AppColors.bg.withValues(alpha: .93), AppColors.bg],
                  stops: const [0, .42, 1],
                ),
              ),
            ),
          ),
          SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 10, 4),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 19),
                  ),
                  Expanded(
                    child: Text(
                      widget.source.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const PrivacyEyeButton(),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? _buildPrefill()
                  : _error || d == null
                      ? _buildUnavailable(d)
                      : ListView(
                          controller: _scroll,
                          padding: const EdgeInsets.fromLTRB(14, 4, 14, 32),
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(18),
                              child: AspectRatio(
                                aspectRatio: 16 / 9,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Container(color: const Color(0xFF153A37)),
                                    if (cover.isNotEmpty)
                                      PrivacyBlur(child: RouteImage(src: widget.source.key, url: cover, fit: BoxFit.cover, errorWidget: const SizedBox.shrink())),
                                    Container(color: Colors.black.withValues(alpha: .16)),
                                    Center(
                                      child: InkWell(
                                        key: const ValueKey('detail-play-overlay'),
                                        onTap: pureGallery ? null : () => _play(ep: _curEp),
                                        child: Container(
                                          width: 54,
                                          height: 54,
                                          decoration: BoxDecoration(
                                            color: d.blocked ? const Color(0x99FFFFFF) : const Color(0xE6FFFFFF),
                                            shape: BoxShape.circle,
                                          ),
                                          child: Icon(
                                            pureGallery
                                                ? Icons.photo_library_outlined
                                                : (d.blocked ? Icons.lock_outline_rounded : Icons.play_arrow_rounded),
                                            size: 32,
                                            color: d.blocked ? AppColors.text3 : AppColors.brand,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (d.blocked || pureGallery || !canPlay)
                                      Positioned(
                                        left: 10,
                                        bottom: 10,
                                        child: BadgePill(d.blocked
                                            ? (d.paidVideo ? d.lockedLabel : '不可播放')
                                            : (pureGallery ? '图集 ${d.imgs.length} 张' : '不可播放')),
                                      ),
                                    if (!d.blocked && _preloadState != _PreloadTagState.hidden)
                                      Positioned(
                                        right: 10,
                                        bottom: 10,
                                        child: AnimatedOpacity(
                                          key: const ValueKey('detail-preload-tag'),
                                          opacity: _preloadState == _PreloadTagState.fading ? 0 : 1,
                                          duration: const Duration(milliseconds: 300),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                            decoration: BoxDecoration(
                                              color: const Color(0xCC0E111A),
                                              borderRadius: BorderRadius.circular(999),
                                              border: Border.all(color: const Color(0x44FFFFFF)),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                if (_preloadState == _PreloadTagState.loading)
                                                  const SizedBox(
                                                    width: 9,
                                                    height: 9,
                                                    child: CircularProgressIndicator(strokeWidth: 1.3, color: Colors.white70),
                                                  )
                                                else
                                                  const Icon(Icons.bolt_rounded, size: 11, color: Color(0xFFFFD08A)),
                                                const SizedBox(width: 4),
                                                Text(
                                                  _preloadState == _PreloadTagState.loading ? '⚡ 预加载中' : '⚡ 可立即播放',
                                                  style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            if (d.noticeText.isNotEmpty || d.error.isNotEmpty) ...[
                              _noticeBar(d.noticeText.isNotEmpty ? d.noticeText : d.error,
                                  key: const ValueKey('detail-notice'), showRetry: d.canRetry || d.transient || d.fetching),
                              const SizedBox(height: 12),
                            ],
                            PrivacyBlur(child: Text(d.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, height: 1.35))),
                            if (detailBadges.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Wrap(
                                key: const ValueKey('detail-badges'),
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final b in sortBadgesByPriority(detailBadges))
                                    BadgePill(b.text, tone: b.tone),
                                ],
                              ),
                            ],
                            if (d.archive.isNotEmpty) ArchiveStatusBar(archive: d.archive, onRetried: (_) => _refreshDetailQuiet()),
                            if (d.author.isNotEmpty) ...[
                              const SizedBox(height: 7),
                              Row(
                                children: [
                                  Flexible(
                                    child: InkWell(
                                      onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                                        builder: (_) => AuthorPage(src: widget.source.key, name: d.author, authorId: d.authorId),
                                      )),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.person_outline_rounded, size: 15, color: AppColors.text2),
                                          const SizedBox(width: 4),
                                          Flexible(child: Text(d.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AppColors.brand, fontWeight: FontWeight.w600))),
                                          const Icon(Icons.chevron_right_rounded, size: 16, color: AppColors.brand),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: _followBusy ? null : _toggleAuthorFollow,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: _followAuthor ? AppColors.brand50 : Colors.white,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: _followAuthor ? AppColors.brand : AppColors.border),
                                      ),
                                      child: Text(
                                        _followBusy ? '处理中' : (_followAuthor ? '已关注作者' : '关注作者'),
                                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: _followAuthor ? AppColors.brand : AppColors.text2),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            if (widget.source.key == 'av' && (d.actor.isNotEmpty || d.studio.isNotEmpty || d.cls.isNotEmpty)) ...[
                              const SizedBox(height: 9),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  if (d.actor.isNotEmpty) _avChip('actor', '演员', d.actor),
                                  if (d.studio.isNotEmpty) _avChip('studio', '片商', d.studio),
                                  if (d.cls.isNotEmpty) _avChip('cls', '分类', d.cls),
                                ],
                              ),
                            ],
                            if (d.tags.isNotEmpty) ...[
                              const SizedBox(height: 9),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final t in d.tags.take(8))
                                    InkWell(
                                      borderRadius: BorderRadius.circular(7),
                                      onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                                        builder: (_) => TagItemsPage(src: widget.source.key, tags: [t], title: '#$t', excludeId: _vid),
                                      )),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                        decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(7)),
                                        child: Text('#$t', style: const TextStyle(fontSize: 10, color: AppColors.text2, fontWeight: FontWeight.w500)),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 12),
                            if (!pureGallery)
                              Row(
                              children: [
                                Expanded(
                                  child: FilledButton.icon(
                                    key: const ValueKey('detail-play-btn'),
                                    onPressed: () => _play(ep: _curEp),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: d.blocked ? AppColors.border : AppColors.brand,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                      minimumSize: const Size(0, 44),
                                    ),
                                    icon: Icon(d.blocked && d.paidVideo ? Icons.lock_outline_rounded : Icons.play_arrow_rounded,
                                        size: 18, color: d.blocked ? AppColors.text2 : null),
                                    label: Text(
                                      d.paidVideo ? d.lockedLabel : '立即播放',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: d.blocked ? AppColors.text2 : null,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 9),
                            Row(
                              children: [
                                _tasteBtn('like', _verdict == 'like' ? '已喜欢' : '喜欢', Icons.thumb_up_alt_outlined),
                                const SizedBox(width: 6),
                                _tasteBtn('ban', _verdict == 'ban' ? '已不喜欢' : '不喜欢', Icons.thumb_down_alt_outlined),
                                if (widget.source.key != 'av' && widget.source.key != 'local') ...[
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: _plainAction(
                                      key: const ValueKey('detail-download-btn'),
                                      icon: allDownloaded ? Icons.download_done_rounded : Icons.download_rounded,
                                      label: allDownloaded ? '已下载' : (_dlBusy ? '加入中' : '下载'),
                                      onTap: allDownloaded ? null : _download,
                                    ),
                                  ),
                                ],
                                if (widget.source.key != 'av' && widget.source.key != 'local' && d.eps.length > 1) ...[
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: _plainAction(
                                      icon: _subbed ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
                                      label: _subBusy ? '处理中' : (_subbed ? '已追剧' : '追剧'),
                                      onTap: _toggleSub,
                                      active: _subbed,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (d.lines.length > 1) ...[
                              const SizedBox(height: 9),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (var i = 0; i < d.lines.length; i++)
                                    InkWell(
                                      onTap: () {
                                        if (_lineIdx == i) return;
                                        setState(() => _lineIdx = i);
                                        // 切换线路后重新预热该线路（保持播放器命中缓存）
                                        if (d.playable && !d.blocked) unawaited(_preloadVideo(d));
                                      },
                                      borderRadius: BorderRadius.circular(8),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: i == _lineIdx ? AppColors.brand : Colors.white,
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: i == _lineIdx ? AppColors.brand : AppColors.border),
                                        ),
                                        child: Text(d.lines[i]['name'] ?? '线路 ${i + 1}', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: i == _lineIdx ? Colors.white : AppColors.text2)),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                            if (siteLink.isNotEmpty) ...[
                              const SizedBox(height: 9),
                              InkWell(
                                onTap: () async {
                                  final uri = Uri.tryParse(siteLink);
                                  var opened = false;
                                  if (uri != null) {
                                    try {
                                      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
                                    } catch (_) {}
                                  }
                                  if (!opened) {
                                    await Clipboard.setData(ClipboardData(text: siteLink));
                                    if (mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                                        content: Text('原站链接已复制，可在 Safari 打开'),
                                        behavior: SnackBarBehavior.floating,
                                        duration: Duration(milliseconds: 1400),
                                      ));
                                    }
                                  }
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.open_in_new_rounded, size: 15, color: AppColors.text2),
                                      SizedBox(width: 6),
                                      Text('原站链接', style: TextStyle(fontSize: 11, color: AppColors.text2, fontWeight: FontWeight.w600)),
                                      Spacer(),
                                      Icon(Icons.copy_rounded, size: 14, color: AppColors.text3),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            if (d.desc.isNotEmpty) ...[
                              const Text('简介', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                              const SizedBox(height: 6),
                              ExpandableDesc(key: const ValueKey('detail-desc'), text: d.desc, maxLines: 4),
                              const SizedBox(height: 16),
                            ],
                            if (d.eps.isNotEmpty) ...[
                              Row(
                                children: [
                                  const Text('选集 / 剧集', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                  const Spacer(),
                                  Text('共 ${d.eps.length} 集', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                                ],
                              ),
                              const SizedBox(height: 9),
                              GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: (_epOpen ? d.eps.length : (d.eps.length > 12 ? 12 : d.eps.length)),
                                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 4,
                                  mainAxisExtent: 76,
                                  mainAxisSpacing: 8,
                                  crossAxisSpacing: 8,
                                ),
                                itemBuilder: (_, i) {
                                  final ep = d.eps[i];
                                  final epNo = ep.ep > 0 ? ep.ep : i + 1;
                                  final on = epNo == _curEp;
                                  final done = _doneEps.contains(epNo);
                                  return InkWell(
                                    borderRadius: BorderRadius.circular(9),
                                    onTap: () => _play(ep: epNo),
                                    child: Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        color: on ? AppColors.brand : Colors.white,
                                        borderRadius: BorderRadius.circular(9),
                                        border: Border.all(color: on ? AppColors.brand : AppColors.border),
                                      ),
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          if (done) ...[
                                            PrivacyBlur(
                                              child: ClipRRect(
                                                borderRadius: BorderRadius.circular(5),
                                                child: AspectRatio(
                                                  aspectRatio: 16 / 9,
                                                  child: Image.network(
                                                    MediaHubApi.epThumbUrl(widget.source.key, _vid, epNo, d.title),
                                                    width: double.infinity,
                                                    fit: BoxFit.cover,
                                                    cacheWidth: 160,
                                                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                          ],
                                          Text(
                                            ep.title.isNotEmpty ? ep.title : '第 $epNo 集',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 11, color: on ? Colors.white : AppColors.text2, fontWeight: FontWeight.w600),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                              if (d.eps.length > 12 && !_epOpen)
                                TextButton(
                                  onPressed: () => setState(() => _epOpen = true),
                                  child: Text('展开全部 ${d.eps.length} 集'),
                                ),
                              const SizedBox(height: 18),
                            ],
                            if (d.imgs.isNotEmpty) ...[
                              Row(
                                children: [
                                  Text(d.playable ? '剧照' : '图片', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                  const Spacer(),
                                  Text('${d.imgs.length} 张', style: const TextStyle(fontSize: 10, color: AppColors.text3)),
                                ],
                              ),
                              const SizedBox(height: 9),
                              // v4.2: 视频详情剧照两列 16:9 纵向展开；合集/图文两列 3:4 完整展开，带 imgsMeta 显示右上可点击「详情 ›」tag，看图器内也支持进子详情
                              GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: d.imgs.length > _imgWindow ? _imgWindow : d.imgs.length,
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 2,
                                  mainAxisSpacing: 10,
                                  crossAxisSpacing: 10,
                                  childAspectRatio: d.playable ? (16 / 9) : (3 / 4),
                                ),
                                itemBuilder: (_, i) {
                                  final u = MediaHubApi.thumbUrl(d.imgs[i], w: 400);
                                  final meta = _imgMetaAt(d, i);
                                  return Stack(
                                    key: ValueKey('detail-img-$i'),
                                    fit: StackFit.expand,
                                    children: [
                                      InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () => Navigator.of(context).push(imageViewerRoute(
                                          ImageViewerPage(
                                            images: d.imgs,
                                            initialIndex: i,
                                            title: d.title,
                                            hasChildAt: (idx) => _imgMetaAt(d, idx) != null,
                                            onOpenChild: (idx) => _openChildFromMeta(d, idx),
                                          ),
                                        )),
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(12),
                                          child: PrivacyBlur(
                                            child: RouteImage(
                                              src: widget.source.key,
                                              url: MediaHubApi.imageUrl(u),
                                              cacheWidth: ImageDecode.cacheWidthForCard((MediaQuery.of(context).size.width - 48) / 2, dpr: MediaQuery.of(context).devicePixelRatio),
                                              fit: BoxFit.cover,
                                              placeholder: const ImgPlaceholder.loading(),
                                              errorWidget: const ImgPlaceholder.failed(),
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (meta != null)
                                        Positioned(
                                          top: 0,
                                          right: 0,
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () => _openChildFromMeta(d, i),
                                            child: Container(
                                              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                                              alignment: Alignment.topRight,
                                              padding: const EdgeInsets.all(6),
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xAA0E111A),
                                                  borderRadius: BorderRadius.circular(999),
                                                  border: Border.all(color: const Color(0x2EFFFFFF)),
                                                ),
                                                child: const Text('详情 ›', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  );
                                },
                              ),
                              if (d.imgs.length > _imgWindow)
                                Padding(
                                  padding: const EdgeInsets.only(top: 10),
                                  child: Center(
                                    child: Text(
                                      '继续下滑加载更多（已展示 $_imgWindow / ${d.imgs.length} 张）',
                                      key: const ValueKey('detail-img-progress'),
                                      style: const TextStyle(fontSize: 11, color: AppColors.text3),
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 18),
                            ],
                            if ((_related.isNotEmpty ? _related : d.related).isNotEmpty || (widget.source.key != 'av' && d.tags.isNotEmpty)) ...[
                              Row(
                                children: [
                                  Text(widget.source.key == 'av' ? '相似推荐' : '相关推荐', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                  const Spacer(),
                                  if (d.tags.isNotEmpty && widget.source.key != 'av')
                                    TextButton(
                                      onPressed: () => Navigator.of(context).push(CupertinoPageRoute(
                                        builder: (_) => TagItemsPage(
                                          src: widget.source.key,
                                          tags: d.tags.take(6).toList(),
                                          title: '更多相似',
                                          excludeId: _vid,
                                        ),
                                      )),
                                      child: const Text('更多相似 ›', style: TextStyle(fontSize: 11)),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              if ((_related.isNotEmpty ? _related : d.related).isNotEmpty)
                                SizedBox(
                                height: 164,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: (_related.isNotEmpty ? _related : d.related).length,
                                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                                  itemBuilder: (_, i) => SizedBox(
                                    width: 176,
                                    child: MediaCard(
                                      item: (_related.isNotEmpty ? _related : d.related)[i],
                                      src: widget.source.key,
                                      videoRatio: true,
                                      onTap: () => Navigator.of(context).push(CupertinoPageRoute(
                                        builder: (_) => DetailPage(source: widget.source, item: (_related.isNotEmpty ? _related : d.related)[i]),
                                      )),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
            ),
          ],
        ),
      ),
        ],
      ),
      ),
    );
  }

  /// 详情下载条目列表（与旧逻辑一致：多集用 eps；单集/无 eps 可播造 ep=1）。
  List<Map<String, dynamic>> _allDlEps(MediaDetail d) {
    if (d.eps.isNotEmpty) {
      return [
        for (final e in d.eps)
          {
            'ep': e.ep > 0 ? e.ep : 1,
            'id': e.id,
            if (e.directUrl.isNotEmpty) 'direct_url': e.directUrl,
          }
      ];
    }
    if (!d.playable) return const [];
    return [
      {'ep': 1, 'id': _vid}
    ];
  }

  int _epOf(Map<String, dynamic> e) => e['ep'] is int ? e['ep'] as int : (int.tryParse('${e['ep'] ?? ''}') ?? 1);

  Future<void> _download() async {
    final d = _detail;
    if (d == null || _dlBusy) return;
    if (d.offline || d.transient) {
      _toast(d.notice.trim().isNotEmpty
          ? d.notice.trim()
          : (d.offline ? '源站找不到这条内容（可能已下架）' : d.noticeText));
      return;
    }
    if (d.paidVideo) {
      _toast('${d.lockedLabel}，当前不可下载');
      return;
    }
    final all = _allDlEps(d);
    if (all.isEmpty) {
      // 纯图集（无 eps、不可播）：后端 /api/s/download 支持图集任务（eps 为空）。
      if (d.imgs.isNotEmpty && d.eps.isEmpty && !d.playable) {
        await _downloadGallery(d);
      }
      return;
    }
    // 已下载的集不再参与下载：只处理未下载集；全部已下载时主按钮已是「已下载」不可点。
    final undownloaded = all.where((e) => !_doneEps.contains(_epOf(e))).toList();
    if (undownloaded.isEmpty) return;
    if (all.length == 1) {
      await _downloadPicks(undownloaded);
      return;
    }
    final picks = undownloaded.map(_epOf).toSet();
    final ok = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      backgroundColor: AppColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Text('选择要下载的集', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setSheet(() {
                        final un = undownloaded.map(_epOf).toSet();
                        if (picks.length == un.length && picks.containsAll(un)) {
                          picks.clear();
                        } else {
                          picks
                            ..clear()
                            ..addAll(un);
                        }
                      }),
                      child: Text(picks.length == undownloaded.length ? '取消全选' : '全选', style: const TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .48),
                  child: GridView.count(
                    shrinkWrap: true,
                    crossAxisCount: 4,
                    childAspectRatio: 1.55,
                    mainAxisSpacing: 7,
                    crossAxisSpacing: 7,
                    children: [
                      for (final e in all)
                        Builder(builder: (_) {
                          final ep = _epOf(e);
                          final done = _doneEps.contains(ep);
                          final on = !done && picks.contains(ep);
                          return InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onTap: done
                                ? null
                                : () => setSheet(() {
                                      if (!picks.add(ep)) picks.remove(ep);
                                    }),
                            child: Container(
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: done ? const Color(0xFFE6ECEA) : (on ? AppColors.brand : Colors.white),
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(color: done ? AppColors.border : (on ? AppColors.brand : AppColors.border)),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '第$ep集',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: done ? AppColors.text3 : (on ? Colors.white : AppColors.text2),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (done)
                                    const Text('已下载', style: TextStyle(fontSize: 9, color: AppColors.text3, height: 1.1)),
                                ],
                              ),
                            ),
                          );
                        }),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: picks.isEmpty ? null : () => Navigator.pop(ctx, undownloaded.where((e) => picks.contains(_epOf(e))).toList()),
                    style: FilledButton.styleFrom(backgroundColor: AppColors.brand, minimumSize: const Size.fromHeight(44)),
                    child: Text('下载已选 ${picks.length} 集', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok != null && ok.isNotEmpty) await _downloadPicks(ok);
  }

  /// 纯图集下载：eps 传空数组，后端按图集任务入队；成功/失败均给出提示。
  Future<void> _downloadGallery(MediaDetail d) async {
    setState(() => _dlBusy = true);
    try {
      final r = await MediaHubApi.instance.sDownloadGallery(src: widget.source.key, id: _vid, title: d.title);
      if (r['ok'] != true) {
        final msg = '${r['msg'] ?? r['error'] ?? ''}'.trim();
        _toast(msg.isNotEmpty ? msg : '加入下载队列失败');
        return;
      }
      _toast('已加入下载队列');
    } catch (e) {
      _toast('下载失败：$e');
    } finally {
      if (mounted) setState(() => _dlBusy = false);
    }
  }

  Future<void> _downloadPicks(List<Map<String, dynamic>> eps) async {
    final d = _detail;
    if (d == null) return;
    setState(() => _dlBusy = true);
    try {
      // 内嵌直链（草榴 media 视频等）没有插件下载能力，走 /api/s/dl_url 直接拉流。
      final directs = eps.where((e) => '${e['direct_url'] ?? ''}'.trim().isNotEmpty).toList();
      if (directs.isNotEmpty) {
        for (final e in directs) {
          final u = '${e['direct_url']}'.trim();
          final seg = Uri.tryParse(u)?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
          final name = seg.isNotEmpty ? seg.last : '';
          final r = await MediaHubApi.instance.sDownloadUrl(url: u, title: d.title, name: name);
          if (r['ok'] != true) throw Exception('${r['msg'] ?? '直链下载入队失败'}');
        }
        final rest = eps.where((e) => '${e['direct_url'] ?? ''}'.trim().isEmpty).toList();
        if (rest.isNotEmpty) {
          await MediaHubApi.instance.sDownload(src: widget.source.key, id: _vid, title: d.title, eps: rest);
        }
      } else {
        await MediaHubApi.instance.sDownload(src: widget.source.key, id: _vid, title: d.title, eps: eps);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已加入下载队列 ${eps.length} 集'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 1500),
        ));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('下载失败：$e')));
    } finally {
      if (mounted) setState(() => _dlBusy = false);
    }
  }

  Future<void> _toggleAuthorFollow() async {
    final d = _detail;
    if (d == null || _followBusy) return;
    setState(() => _followBusy = true);
    try {
      await MediaHubApi.instance.followToggle(
        src: widget.source.key,
        aid: d.authorId.isNotEmpty ? d.authorId : d.author,
        name: d.author,
      );
      if (mounted) setState(() => _followAuthor = !_followAuthor);
    } catch (_) {}
    if (mounted) setState(() => _followBusy = false);
  }

  Future<void> _toggleSub() async {
    final d = _detail;
    if (d == null || _subBusy) return;
    setState(() => _subBusy = true);
    try {
      if (_subbed) {
        await MediaHubApi.instance.subRemove(widget.source.key, _vid);
      } else {
        await MediaHubApi.instance.subAdd(src: widget.source.key, vid: _vid, title: d.title);
      }
      if (mounted) setState(() => _subbed = !_subbed);
    } catch (_) {}
    if (mounted) setState(() => _subBusy = false);
  }

  /// AV 详情聚合 chip：演员/片商/分类 → 对应 kind 聚合列表页。
  Widget _avChip(String kind, String label, String value) {
    return InkWell(
      key: ValueKey('av-chip-$kind'),
      borderRadius: BorderRadius.circular(7),
      onTap: () => Navigator.of(context).push(CupertinoPageRoute(
        builder: (_) => KindItemsPage(src: 'av', kind: '$kind/$value', title: '$label · $value'),
      )),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(7)),
        child: Text('$label · $value', style: const TextStyle(fontSize: 10, color: AppColors.text2, fontWeight: FontWeight.w500)),
      ),
    );
  }

  Widget _plainAction({Key? key, required IconData icon, required String label, VoidCallback? onTap, bool active = false}) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        height: 40,
        decoration: BoxDecoration(
          color: active ? AppColors.brand50 : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? AppColors.brand : AppColors.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: onTap == null ? AppColors.text3 : (active ? AppColors.brand : AppColors.text2)),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: onTap == null ? AppColors.text3 : (active ? AppColors.brand : AppColors.text2))),
          ],
        ),
      ),
    );
  }

  Map<String, String>? _imgMetaAt(MediaDetail d, int i) {
    if (i < 0 || i >= d.imgsMeta.length) return null;
    final m = d.imgsMeta[i];
    if ((m['vid'] ?? '').isNotEmpty || (m['link'] ?? '').isNotEmpty) return m;
    return null;
  }

  void _openChildFromMeta(MediaDetail d, int i) {
    final m = _imgMetaAt(d, i);
    if (m == null) return;
    final vid = (m['vid'] ?? '').trim();
    final link = (m['link'] ?? '').trim();
    if (vid.isEmpty) {
      // 只有外链（如 mds 图文跳源站/草榴帖链接）：与 Web 一致，用外部浏览器打开。
      if (link.startsWith('http://') || link.startsWith('https://')) {
        unawaited(launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication));
      }
      return;
    }
    final targetSrcKey = widget.source.key == 'caoliu' ? 'caoliu' : 'mds';
    final targetSrc = findSource(targetSrcKey) ?? widget.source;
    final childItem = MediaItem(
      id: vid,
      title: (m['title'] ?? '').isNotEmpty ? m['title']! : d.title,
      cover: i < d.imgs.length ? d.imgs[i] : d.cover,
      src: targetSrcKey,
      type: 'image',
    );
    Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: targetSrc, item: childItem)));
  }

  Future<void> _setTaste(String verdict) async {
    final d = _detail;
    if (d == null || _tasteBusy) return;
    final nv = _verdict == verdict ? '' : verdict;
    final prev = _verdict;
    final leavingLike = prev == 'like' && nv != 'like';
    if (leavingLike) {
      final ok = await confirmUnlike(context, title: d.title);
      if (!ok || !mounted) return;
    }
    setState(() {
      _tasteBusy = true;
      _verdict = nv.isEmpty ? null : nv;
    });
    try {
      final r = await MediaHubApi.instance.tasteSet(
        src: widget.source.key,
        vid: _vid,
        verdict: nv,
        confirmed: leavingLike,
        title: d.title,
        cover: d.cover,
        kind: d.imgs.isNotEmpty && !d.playable ? 'image' : 'video',
        url: '',
      );
      if (!mounted) return;
      setState(() => _verdict = r);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(nv == 'like' ? '已加入我的喜欢（保存至 NAS）' : nv == 'ban' ? '已标记不喜欢' : '已取消喜欢（NAS 文件已保留）'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 1200),
      ));
    } catch (_) {
      if (mounted) setState(() => _verdict = prev);
    } finally {
      if (mounted) setState(() => _tasteBusy = false);
    }
  }

  Widget _tasteBtn(String verdict, String label, IconData icon) {
    final on = _verdict == verdict;
    final ban = verdict == 'ban';
    return Expanded(
      child: InkWell(
        onTap: () => _setTaste(verdict),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            color: on ? (ban ? const Color(0xFFFFF1F1) : AppColors.brand50) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: on ? (ban ? AppColors.danger : AppColors.brand) : AppColors.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: on ? (ban ? AppColors.danger : AppColors.brand) : AppColors.text2),
              const SizedBox(width: 5),
              Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: on ? (ban ? AppColors.danger : AppColors.brand) : AppColors.text2)),
            ],
          ),
        ),
      ),
    );
  }

}

/// 详情简介折叠（v5.7）：默认最多 4 行，用 TextPainter 实测是否超出；
/// 超出才显示「展开」，展开后可「收起」；≤4 行不显示按钮。
class ExpandableDesc extends StatefulWidget {
  final String text;
  final int maxLines;
  const ExpandableDesc({super.key, required this.text, this.maxLines = 4});

  @override
  State<ExpandableDesc> createState() => _ExpandableDescState();
}

class _ExpandableDescState extends State<ExpandableDesc> {
  bool _expanded = false;

  static const _style = TextStyle(fontSize: 12, color: AppColors.text2, height: 1.65);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite
          ? constraints.maxWidth
          : MediaQuery.sizeOf(context).width - 28;
      final tp = TextPainter(
        text: TextSpan(text: widget.text, style: _style),
        maxLines: widget.maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        ellipsis: '…',
      )..layout(maxWidth: width);
      final overflow = tp.didExceedMaxLines;
      tp.dispose();
      if (!overflow) {
        return PrivacyBlur(sigma: 8, child: Text(widget.text, style: _style));
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PrivacyBlur(
            sigma: 8,
            child: Text(
              widget.text,
              maxLines: _expanded ? null : widget.maxLines,
              overflow: _expanded ? TextOverflow.visible : TextOverflow.ellipsis,
              style: _style,
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: InkWell(
              key: const ValueKey('detail-desc-toggle'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_expanded ? '收起' : '展开', style: const TextStyle(fontSize: 12, color: AppColors.brand, fontWeight: FontWeight.w600)),
                    Icon(_expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 16, color: AppColors.brand),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    });
  }
}

/// 详情页视频区右下角的临时预加载 tag 状态（v4.6）。
enum _PreloadTagState { hidden, loading, ready, fading }
