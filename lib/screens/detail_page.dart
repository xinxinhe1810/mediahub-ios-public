import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../player/mh_video.dart';
import '../services/route_prefs.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../services/playback_resume.dart';
import '../state/privacy.dart';
import '../theme/tokens.dart';
import '../widgets/confirm_unlike.dart';
import '../widgets/media_card.dart';
import '../widgets/route_image.dart';
import '../navigation/transitions.dart';
import '../widgets/privacy_eye.dart';
import 'author_gallery_pages.dart';
import 'image_grid_page.dart';
import 'image_viewer_page.dart';
import 'tags_pages.dart';
import 'player_page.dart';

class DetailPage extends StatefulWidget {
  final SourceDef source;
  final MediaItem item;
  const DetailPage({super.key, required this.source, required this.item});

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  bool _epOpen = false;
  int _imgWindow = 24; // 长帖按批展开防 shrinkWrap 一次性解码百图 OOM，绝不用 +N 遮挡
  MediaDetail? _detail;
  List<MediaItem> _related = const [];
  bool _loading = true;
  bool _error = false;

  // 详情页原地播放器（不直接跳全屏）：先原地播，再放大到全屏
  MhVideoController? _inlineCtrl;
  Set<int> _doneEps = {};
  int _inlineEp = 0;
  int _inlineSeq = 0;
  bool _inlineLoading = false;
  bool _inlineReady = false;
  bool _inlineError = false;
  bool _inlinePlaying = false;
  List<SubtitleCue> _subCues = const [];
  String? _cueText;
  Map<String, String> _inlineHeaders = const {};
  String _inlineRoute = 'proxy';
  String? _routeManual;
  String _inlineUrl = '';
  int _lastSaveMs = 0;
  bool _wasPlayingBeforePrivacy = false;
  String? _verdict;
  bool _tasteBusy = false;
  bool _subbed = false;
  bool _dlBusy = false;
  bool _subBusy = false;
  bool _followAuthor = false;
  bool _followBusy = false;
  int _lineIdx = 0;

  /// 详情接口有些源（dy/hv/av/local/插件源）不回 id，必须回退到列表条目 id。
  String get _vid {
    final x = _detail;
    return (x != null && x.id.isNotEmpty) ? x.id : widget.item.id;
  }

  @override
  void initState() {
    super.initState();
    Privacy.enabled.addListener(_onPrivacyChanged);
    _load();
  }

  void _onPrivacyChanged() {
    if (!mounted) return;
    final c = _inlineCtrl;
    if (c == null) return;
    if (Privacy.enabled.value) {
      _wasPlayingBeforePrivacy = c.value.isPlaying;
      if (c.value.isPlaying) c.pause();
      if (mounted) setState(() { _inlinePlaying = false; });
    } else if (_wasPlayingBeforePrivacy && c.value.isInitialized) {
      c.play();
      if (mounted) setState(() { _inlinePlaying = true; });
      _wasPlayingBeforePrivacy = false;
    }
  }

  @override
  void dispose() {
    Privacy.enabled.removeListener(_onPrivacyChanged);
    final c = _inlineCtrl;
    if (c != null && c.value.isInitialized && c.value.position.inSeconds > 0) {
      PlaybackResume.save(widget.source.key, _vid, c.value.position, force: true);
    }
    _inlineCtrl?.removeListener(_onInlineTick);
    _inlineCtrl?.dispose();
    super.dispose();
  }

  void _onInlineTick() {
    if (!mounted || _inlineCtrl == null) return;
    final v = _inlineCtrl!.value;
    if (v.isInitialized && v.position.inSeconds > 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastSaveMs >= 1000) {
        _lastSaveMs = now;
        PlaybackResume.save(widget.source.key, _vid, v.position);
      }
    }
    final cue = subtitleTextAt(_subCues, v.position.inMilliseconds / 1000.0);
    if (v.isPlaying != _inlinePlaying || cue != _cueText) {
      setState(() {
        _inlinePlaying = v.isPlaying;
        _cueText = cue;
      });
    }
  }

  Future<void> _disposeInline() async {
    _inlineSeq++;
    final old = _inlineCtrl;
    _inlineCtrl = null;
    old?.removeListener(_onInlineTick);
    await old?.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = false;
    });
    try {
      final d = await MediaHubApi.instance.detail(widget.source.key, widget.item.id);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _loading = false;
        _error = d.title.isEmpty && d.imgs.isEmpty && d.eps.isEmpty;
      });
      if (_error) return;
      // v4.2: 仅可播放内容预热 m3u8，不对图集/图文/帖子发无效播放请求
      if (d.playable) {
        MediaHubApi.instance.prefetchPlaylist(widget.source.key, _vid);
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
        MediaHubApi.instance.sRelated(widget.source.key, _vid).then((rows) {
          if (mounted && rows.isNotEmpty) setState(() => _related = rows);
        });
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

  Future<void> _play({int ep = 1}) async {
    final d = _detail;
    if (d == null) return;
    final sameEp = _inlineEp == ep;
    if (!d.playable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这条内容暂不可播放'), behavior: SnackBarBehavior.floating),
      );
      return;
    }
    // 同一集：原地暂停/继续，不重新初始化（先比较旧集号再更新，修复切集不生效）
    if (_inlineCtrl != null && sameEp && _inlineReady) {
      if (_inlineCtrl!.value.isPlaying) {
        await _inlineCtrl!.pause();
      } else {
        await _inlineCtrl!.play();
      }
      return;
    }
    _inlineEp = ep;
    final seq = ++_inlineSeq;
    final old = _inlineCtrl;
    _inlineCtrl = null;
    old?.removeListener(_onInlineTick);
    await old?.dispose();
    if (!mounted) return;
    setState(() {
      _inlineEp = ep;
      _inlineLoading = true;
      _inlineReady = false;
      _inlineError = false;
      _inlinePlaying = false;
      _subCues = const [];
      _cueText = null;
    });
    final lineId = d.lines.isNotEmpty ? d.lines[_lineIdx.clamp(0, d.lines.length - 1)]['id'] : null;
    _routeManual = RoutePrefs.videoSync(widget.source.key) ?? await RoutePrefs.manualVideo(widget.source.key);
    final t0 = DateTime.now();
    final info = await MediaHubApi.instance.playInfo(widget.source.key, _vid, ep: ep, epid: lineId,
        forceProxy: _routeManual == 'proxy', forceDirect: _routeManual == 'direct');
    if (!mounted || seq != _inlineSeq) return;
    if (!mounted || seq != _inlineSeq) return;
    _inlineHeaders = info.headers;
    _inlineRoute = info.route;
    _inlineUrl = info.url;
    var c = MhVideoController.networkUrl(Uri.parse(info.url), httpHeaders: info.headers);
    _inlineCtrl = c;
    c.addListener(_onInlineTick);
    try {
      try {
        await c.initialize();
      } catch (_) {
        // 直连失败/AVPlayer 拒绝该头时，自动回落到 NAS 代理地址
        if (info.route == 'proxy') rethrow;
        if (!mounted || seq != _inlineSeq) return;
        final fallback = PlayInfo(
          MediaHubApi.playUrl(widget.source.key, _vid, ep: ep),
          const {},
          widget.source.key == 'av' || widget.source.key == 'local' ? 'local' : 'proxy',
        );
        _inlineUrl = fallback.url;
        _inlineHeaders = const {};
        _inlineRoute = fallback.route;
        var switched = false;
        try {
          await c.openUrl(fallback.url, newHeaders: const {});
          switched = true;
        } catch (_) {}
        if (!switched) {
          c.removeListener(_onInlineTick);
          try { await c.dispose(); } catch (_) {}
          c = MhVideoController.networkUrl(Uri.parse(fallback.url));
          _inlineCtrl = c;
          c.addListener(_onInlineTick);
          await c.initialize();
        }
      }
      MediaHubApi.instance.reportRoute(widget.source.key, 'video', _inlineRoute,
          DateTime.now().difference(t0).inMilliseconds, true,
          extra: {'kernel': c.kernel, 'open_ms': c.lastOpenMs, 'ready_ms': c.lastReadyMs});
      if (!mounted || seq != _inlineSeq) {
        await c.dispose();
        return;
      }
      try {
        final sec = await PlaybackResume.load(widget.source.key, _vid);
        if (sec > 3 && c.value.duration.inSeconds > sec + 2) {
          await c.seekTo(Duration(seconds: sec));
        }
      } catch (_) {}
      await c.play();
      if (!mounted || seq != _inlineSeq) return;
      setState(() {
        _inlineLoading = false;
        _inlineReady = true;
        _inlinePlaying = true;
      });
      if (widget.source.key == 'av') {
        final cues = await MediaHubApi.instance.avSubtitles(_vid);
        if (mounted && seq == _inlineSeq) _subCues = cues;
      }
    } catch (_) {
      MediaHubApi.instance.reportRoute(widget.source.key, 'video', _inlineRoute,
          DateTime.now().difference(t0).inMilliseconds, false);
      try {
        c.removeListener(_onInlineTick);
        await c.dispose();
      } catch (_) {}
      if (_inlineCtrl == c) _inlineCtrl = null;
      if (mounted && seq == _inlineSeq) {
        setState(() {
          _inlineLoading = false;
          _inlineError = true;
        });
      }
    }
  }

  Future<void> _resetInlineRoute() async {
    await RoutePrefs.setManualVideo(widget.source.key, null);
    _routeManual = null;
    if (!mounted) return;
    final ep = _inlineEp;
    await _disposeInline();
    if (mounted) setState(() { _inlineEp = 0; _inlineReady = false; _inlineLoading = false; _cueText = null; });
    if (ep > 0) await _play(ep: ep);
  }

  Future<void> _toggleInlineRoute() async {
    if (_inlineRoute != 'direct' && _inlineRoute != 'proxy') return;
    final target = _inlineRoute == 'direct' ? 'proxy' : 'direct';
    await RoutePrefs.setManualVideo(widget.source.key, target);
    _routeManual = target;
    if (!mounted) return;
    final ep = _inlineEp;
    final c = _inlineCtrl;
    if (c != null && c.value.isInitialized && c.value.position.inSeconds > 0) {
      PlaybackResume.save(widget.source.key, _vid, c.value.position, force: true);
    }
    await _disposeInline();
    if (mounted) setState(() { _inlineEp = 0; _inlineReady = false; _inlineLoading = false; _cueText = null; });
    if (ep > 0) await _play(ep: ep);
  }

  Future<void> _openFullscreen() async {
    final d = _detail;
    if (d == null || _inlineEp == 0) return;
    final c = _inlineCtrl;
    final wasPlaying = c?.value.isPlaying ?? false;
    final startPos = c?.value.position ?? Duration.zero;
    final routeBefore = _inlineRoute;
    await c?.pause();
    c?.removeListener(_onInlineTick);
    if (!mounted) return;
    final res = await Navigator.of(context).push(fadeScaleRoute(PlayerPage(
        url: _inlineUrl.isNotEmpty ? _inlineUrl : MediaHubApi.playUrl(widget.source.key, _vid, ep: _inlineEp),
        title: d.title,
        sourceName: widget.source.name,
        src: widget.source.key,
        id: _vid,
        headers: _inlineHeaders,
        route: _inlineRoute,
        initialPosition: startPos,
        initialEp: _inlineEp > 0 ? _inlineEp : 1,
        episodes: d.eps,
        doneEps: _doneEps,
        controller: c != null && c.value.isInitialized ? c : null,
      )));
    if (!mounted) return;
    final manualAfter = RoutePrefs.videoSync(widget.source.key);
    final routeAfter = (res is Map && res['route'] != null)
        ? '${res['route']}'
        : (manualAfter != null && manualAfter != routeBefore ? manualAfter : routeBefore);
    if (manualAfter != null) _routeManual = manualAfter;
    if (routeAfter != routeBefore) {
      // 全屏里切了线路：内联播放器用新线路重建
      await _disposeInline();
      final ep = _inlineEp;
      if (mounted) setState(() { _inlineEp = 0; _inlineReady = false; _inlineLoading = false; _cueText = null; });
      if (ep > 0) await _play(ep: ep);
      return;
    }
    final cur = _inlineCtrl;
    if (cur != null) {
      cur.addListener(_onInlineTick);
      try {
        final sec = await PlaybackResume.load(widget.source.key, _vid);
        if (cur.value.isInitialized && sec > 3 && cur.value.duration.inSeconds > sec + 2) {
          await cur.seekTo(Duration(seconds: sec));
        }
      } catch (_) {}
      if (wasPlaying) await cur.play();
      if (mounted) setState(() { _inlinePlaying = cur.value.isPlaying; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    final cover = MediaHubApi.imageUrl((d?.cover.isNotEmpty == true ? d!.cover : widget.item.cover));
    final siteLink = d == null ? '' : (d.sourceUrl.isNotEmpty ? d.sourceUrl : MediaHubApi.siteUrl(widget.source.key, _vid));
    return Scaffold(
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
                  ? const Center(child: CupertinoActivityIndicator(radius: 14))
                  : _error || d == null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (widget.item.cover.isNotEmpty)
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(14),
                                    child: SizedBox(
                                      width: 132,
                                      height: 176,
                                      child: RouteImage(src: widget.source.key, url: MediaHubApi.imageUrl(widget.item.cover), fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
                                    ),
                                  ),
                                const SizedBox(height: 12),
                                Text(widget.item.title.isEmpty ? '详情加载失败' : widget.item.title,
                                    textAlign: TextAlign.center, style: const TextStyle(color: AppColors.text, fontSize: 14, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 6),
                                Text((d?.error.isNotEmpty == true) ? d!.error : '原站详情暂时不可用，已保留你的喜欢记录',
                                    textAlign: TextAlign.center, style: const TextStyle(color: AppColors.text2, fontSize: 12)),
                                const SizedBox(height: 12),
                                CupertinoButton.filled(onPressed: _load, color: AppColors.brand, child: const Text('重试')),
                              ],
                            ),
                          ),
                        )
                      : ListView(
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
                                    if (_inlineEp == 0) ...[
                                      if (cover.isNotEmpty) PrivacyBlur(child: RouteImage(src: widget.source.key, url: cover, fit: BoxFit.cover, errorWidget: const SizedBox.shrink())),
                                      Container(color: Colors.black.withValues(alpha: .16)),
                                      Center(
                                        child: InkWell(
                                          onTap: () => _play(),
                                          child: Container(
                                            width: 54,
                                            height: 54,
                                            decoration: const BoxDecoration(color: Color(0xE6FFFFFF), shape: BoxShape.circle),
                                            child: const Icon(Icons.play_arrow_rounded, size: 32, color: AppColors.brand),
                                          ),
                                        ),
                                      ),
                                      const Positioned(
                                        left: 10,
                                        bottom: 10,
                                        child: BadgePill('可播放'),
                                      ),
                                    ] else ...[
                                      if (_inlineReady && _inlineCtrl != null)
                                        Center(
                                          child: AspectRatio(
                                            aspectRatio: _inlineCtrl!.value.aspectRatio > 0 ? _inlineCtrl!.value.aspectRatio : 16 / 9,
                                            child: PrivacyVideo(
                                              sigma: 12,
                                              fallback: cover.isNotEmpty ? RouteImage(src: widget.source.key, url: cover, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()) : null,
                                              child: _inlineCtrl!.buildVideo(),
                                            ),
                                          ),
                                        ),
                                      if (_inlineLoading)
                                        const Center(child: CupertinoActivityIndicator(radius: 16, color: Colors.white)),
                                      if (_inlineError)
                                        Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Text('播放失败', style: TextStyle(color: Colors.white70, fontSize: 12)),
                                              const SizedBox(height: 6),
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  CupertinoButton(
                                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                                    color: AppColors.brand,
                                                    onPressed: () => _play(ep: _inlineEp),
                                                    child: const Text('重试', style: TextStyle(fontSize: 11)),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  CupertinoButton(
                                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                                    color: AppColors.brand,
                                                    onPressed: _openFullscreen,
                                                    child: const Text('全屏播放', style: TextStyle(fontSize: 11)),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                      if (_inlineReady && !_inlinePlaying)
                                        Center(
                                          child: InkWell(
                                            onTap: () => _play(ep: _inlineEp),
                                            child: Container(
                                              width: 48,
                                              height: 48,
                                              decoration: const BoxDecoration(color: Color(0x99000000), shape: BoxShape.circle),
                                              child: const Icon(Icons.play_arrow_rounded, size: 30, color: Colors.white),
                                            ),
                                          ),
                                        ),
                                      if ((_cueText ?? '').isNotEmpty)
                                        Positioned(
                                          left: 12,
                                          right: 12,
                                          bottom: 34,
                                          child: IgnorePointer(
                                            child: Center(
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(7)),
                                                child: Text(
                                                  _cueText ?? '',
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.3, fontWeight: FontWeight.w500),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      Positioned(
                                        right: 48,
                                        top: 8,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: (_inlineRoute == 'direct' || _inlineRoute == 'proxy') ? _toggleInlineRoute : null,
                                          onLongPress: _resetInlineRoute,
                                          child: Container(
                                            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                                            alignment: Alignment.center,
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                            decoration: BoxDecoration(color: const Color(0xAA000000), borderRadius: BorderRadius.circular(10)),
                                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                                              Text(_inlineRoute == 'local' ? '本地' : (_inlineRoute == 'proxy' ? '代理' : 'CDN'), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                                              if (_inlineRoute == 'direct' || _inlineRoute == 'proxy') ...[
                                                const SizedBox(width: 3),
                                                const Icon(Icons.swap_horiz_rounded, color: Colors.white70, size: 11),
                                              ],
                                            ]),
                                          ),
                                        ),
                                      ),
                                      Positioned(
                                        right: 8,
                                        top: 8,
                                        child: InkWell(
                                          onTap: _openFullscreen,
                                          customBorder: const CircleBorder(),
                                          child: Container(
                                            width: 34,
                                            height: 34,
                                            decoration: const BoxDecoration(color: Color(0x77000000), shape: BoxShape.circle),
                                            child: const Icon(Icons.fullscreen_rounded, size: 20, color: Colors.white),
                                          ),
                                        ),
                                      ),
                                      Positioned(
                                        left: 8,
                                        top: 8,
                                        child: InkWell(
                                          onTap: () async {
                                            await _disposeInline();
                                            if (mounted) setState(() { _inlineEp = 0; _inlineReady = false; _inlineLoading = false; _inlineError = false; _cueText = null; });
                                          },
                                          customBorder: const CircleBorder(),
                                          child: Container(
                                            width: 34,
                                            height: 34,
                                            decoration: const BoxDecoration(color: Color(0x77000000), shape: BoxShape.circle),
                                            child: const Icon(Icons.close_rounded, size: 19, color: Colors.white),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            PrivacyBlur(child: Text(d.title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, height: 1.35))),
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
                            Row(
                              children: [
                                Expanded(
                                  child: FilledButton.icon(
                                    onPressed: () async {
                                      final c = _inlineCtrl;
                                      if (c != null && c.value.isInitialized) {
                                        if (c.value.isPlaying) { await c.pause(); } else { await c.play(); }
                                      } else {
                                        await _play(ep: _inlineEp > 0 ? _inlineEp : 1);
                                      }
                                    },
                                    style: FilledButton.styleFrom(
                                      backgroundColor: AppColors.brand,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                      minimumSize: const Size(0, 44),
                                    ),
                                    icon: Icon(_inlinePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 18),
                                    label: Text(
                                      _inlineCtrl?.value.isInitialized == true ? (_inlinePlaying ? '暂停' : '继续播放') : '立即播放',
                                      style: const TextStyle(fontWeight: FontWeight.w600),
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
                                      icon: Icons.download_rounded,
                                      label: _dlBusy ? '加入中' : '下载',
                                      onTap: _download,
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
                                      onTap: () async {
                                        if (_lineIdx == i) return;
                                        setState(() => _lineIdx = i);
                                        if (_inlineEp > 0) {
                                          final keepEp = _inlineEp;
                                          await _disposeInline();
                                          if (mounted) setState(() { _inlineEp = 0; _inlineReady = false; _inlineLoading = false; _cueText = null; });
                                          _play(ep: keepEp);
                                        }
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
                              PrivacyBlur(sigma: 8, child: Text(d.desc, style: const TextStyle(fontSize: 12, color: AppColors.text2, height: 1.65))),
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
                                  final on = epNo == (_inlineEp > 0 ? _inlineEp : 1);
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
                                              cacheWidth: 400,
                                              fit: BoxFit.cover,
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
                                    child: OutlinedButton(
                                      onPressed: () => setState(() => _imgWindow += 24),
                                      child: Text('继续展开更多图片（已展示 $_imgWindow / ${d.imgs.length} 张）'),
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 18),
                            ],
                            if ((_related.isNotEmpty ? _related : d.related).isNotEmpty || d.tags.isNotEmpty) ...[
                              Row(
                                children: [
                                  const Text('相关推荐', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                  const Spacer(),
                                  if (d.tags.isNotEmpty)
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
    );
  }

  Future<void> _download() async {
    final d = _detail;
    if (d == null || _dlBusy) return;
    if (d.eps.isEmpty && !d.playable) return;
    final all = d.eps.isNotEmpty
        ? d.eps.map((e) => {'ep': e.ep > 0 ? e.ep : 1, 'id': e.id}).cast<Map<String, dynamic>>().toList()
        : [
            {'ep': 1, 'id': _vid}
          ];
    if (all.length == 1) {
      await _downloadPicks(all);
      return;
    }
    final picks = all.map((e) => e['ep'] is int ? e['ep'] as int : 1).toSet();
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
                      onPressed: () => setSheet(() => picks.length == all.length ? picks.clear() : picks.addAll(all.map((e) => (e['ep'] is int ? e['ep'] as int : 1)))),
                      child: Text(picks.length == all.length ? '取消全选' : '全选', style: const TextStyle(fontSize: 12)),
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
                        InkWell(
                          borderRadius: BorderRadius.circular(9),
                          onTap: () => setSheet(() {
                            final ep = e['ep'] is int ? e['ep'] as int : 1;
                            if (!picks.add(ep)) picks.remove(ep);
                          }),
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: picks.contains(e['ep']) ? AppColors.brand : Colors.white,
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(color: picks.contains(e['ep']) ? AppColors.brand : AppColors.border),
                            ),
                            child: Text('第${e['ep']}集', style: TextStyle(fontSize: 11, color: picks.contains(e['ep']) ? Colors.white : AppColors.text2, fontWeight: FontWeight.w600)),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: picks.isEmpty ? null : () => Navigator.pop(ctx, all.where((e) => picks.contains(e['ep'])).toList()),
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

  Future<void> _downloadPicks(List<Map<String, dynamic>> eps) async {
    final d = _detail;
    if (d == null) return;
    setState(() => _dlBusy = true);
    try {
      await MediaHubApi.instance.sDownload(src: widget.source.key, id: _vid, title: d.title, eps: eps);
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

  Widget _plainAction({required IconData icon, required String label, VoidCallback? onTap, bool active = false}) {
    return InkWell(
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
    if (vid.isEmpty) return;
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
