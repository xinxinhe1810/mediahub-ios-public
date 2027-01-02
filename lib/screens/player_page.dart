import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../player/local_hls_proxy.dart';
import '../player/mh_video.dart';
import '../services/playback_resume.dart';

import '../api/mediahub_api.dart';
import '../services/client_resolver.dart';
import '../models/models.dart';
import '../services/last_route.dart';
import '../services/playback_settings.dart';
import '../services/route_prefs.dart';
import '../services/reason_text.dart';
import '../state/privacy.dart';
import '../theme/tokens.dart';
import '../widgets/glass_surface.dart';
import '../widgets/privacy_eye.dart';

/// 全屏播放器（v4.3 设计稿 player / land / drawer + 手势/菜单增强）：
/// - 竖屏全屏播放：顶部标题/线路/锁屏/蒙眼/菜单，中部快退10s · 播放 · 快进10s，底部进度条与控制条；
/// - 横屏单列 222pt 选集抽屉：分段 chips + 剧集行（已下载预览/在线编号/当前集高亮）；
/// - 手势：底部进度条带（上下约 60px）横滑 seek、中部右滑/下滑退出、双击左右 ±10s、长按 2x 倍速；
/// - 播放菜单：硬解/软解切换、倍速、字幕字号/描边/背景、音轨、连播开关；
/// - 切集按逻辑分集独立续播，进度按分集落盘；播完可自动连播下一集。
class PlayerPage extends StatefulWidget {
  final String url;
  final String title;
  final String sourceName;
  final String src;
  final String id;
  final String epid;
  /// 详情页当前选中的线路 id（与 epid 区分：epid 兼容旧调用方，lineId 用于逐集推导播放标识）。
  final String lineId;
  /// 线路名称/标识（用于同源记住上次成功线路，与线路列表按 code/name/id 匹配）。
  final String lineKey;
  /// 详情页/图集封面：首次解析/缓冲与切集加载态做封面兜底（模糊+遮罩+小转圈）。
  final String cover;
  final Map<String, String> headers;
  final String route;
  final Duration initialPosition;
  final int initialEp;
  final List<Episode> episodes;
  final Set<int> doneEps;
  /// 传入已初始化的控制器时直接使用（保留公开接口兼容）。
  final MhVideoController? controller;

  /// 测试注入：替换真实解码控制器 / 初始化过程（用于验证切集过渡、线路切换）。
  static MhVideoController Function(String url, Map<String, String> headers, String decodePref)? debugControllerFactory;
  /// 测试观测：进度 ≥90% 触发的下一集预加载次数（v5.9）。
  static int debugNearEndPreloads = 0;

  static Future<void> Function(MhVideoController ctrl)? debugInitializeHook;
  /// 测试注入：替换直连失败回落到代理时的 openUrl（验证 fallback 目标地址）。
  static Future<void> Function(MhVideoController ctrl, String url, Map<String, String> headers)? debugOpenUrlHook;

  const PlayerPage({
    super.key,
    required this.url,
    required this.title,
    required this.sourceName,
    this.src = '',
    this.id = '',
    this.epid = '',
    this.lineId = '',
    this.lineKey = '',
    this.cover = '',
    this.headers = const {},
    this.route = 'proxy',
    this.initialPosition = Duration.zero,
    this.initialEp = 1,
    this.episodes = const [],
    this.doneEps = const {},
    this.controller,
  });

  /// 下一个逻辑集号（按 eps 顺序，无下一集返回 null）——与详情页连播判定共用。
  static int? nextEpisodeFor(List<Episode> eps, int cur) {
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
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  late MhVideoController _controller;
  bool _ready = false;
  bool _error = false;
  bool _showOverlay = true;
  bool _playing = false;
  bool _locked = false;
  Timer? _hideTimer;
  // v5.6: 播放中轻量进度刷新（仅播放且前台运行；暂停/后台/拖动时停）
  Timer? _progressTimer;
  bool _foreground = true;
  // 上次 build 已渲染的位置/时长：ticker 仅在真正有变化时 setState，避免空转帧
  Duration _builtPos = Duration.zero;
  Duration _builtDur = Duration.zero;
  // v5.6: 蒙眼开启时暂停；记录此前是否在播放，关闭蒙眼后恢复
  bool _resumeAfterPrivacy = false;
  // v4.9: 起播后等播放位置前进（首帧已渲染）立即收起播放按钮/遮罩；暂停才显示
  bool _awaitingStartHide = false;
  bool _wasPlaying = false;
  Duration _lastPos = Duration.zero;
  List<SubtitleCue> _cues = const [];
  String? _cueText;
  bool _subtitlesOn = true;
  bool _muted = true;
  double _speed = 1.0;
  String _route = 'proxy';
  String _url = '';
  Map<String, String> _headers = const {};
  bool _seeking = false;
  double _seekValue = 0;
  int _lastSaveMs = 0;
  bool _ownsController = true;
  bool _switchingRoute = false;
  bool _resolving = false;
  bool _resolveError = false;
  String _resolveNotice = '';
  bool _epDrawerOpen = false;
  int _epRange = 0;
  int _curEp = 1;

  // 切集过渡：旧集画面保留到新集首帧 ready；覆盖层显示集号 loading
  bool _epSwitching = false;
  int _pendingEp = 1;

  String? _manualPref;

  // ---- v4.3 增强：手势 / 播放菜单 / 解码 / 字幕样式 / 音轨 / 连播 ----
  String _decodePref = 'auto';
  double _volume = 1.0;
  bool _menuOpen = false;
  bool _autoNext = true;
  bool _completed = false;
  bool _advanced = false; // 播放器是否已自动切到下一集
  int? _prefetchedEp;
  // v5.9: 进度 ≥90% 时触发下一集预加载的集号（同一集只触发一次；切集/就绪后重置）
  int? _nearEndPreloadedEp;

  // 手势状态
  String? _hud;
  IconData? _hudIcon;
  Timer? _hudTimer;
  double _dragSeekSec = 0;
  bool _dragSeeking = false;
  bool _panInSeekBand = false;
  double _panDx = 0;
  double _panDy = 0;
  bool _panExitArmed = false;
  bool _boost = false;
  double _boostPrevSpeed = 1.0;
  final GlobalKey _progressBandKey = GlobalKey();

  bool get _isLandscape => MediaQuery.of(context).orientation == Orientation.landscape;

  String get _displayTitle => widget.episodes.length > 1 && widget.title.isNotEmpty
      ? '${widget.title} · 第 $_curEp 集'
      : widget.title;

  String get _routeText {
    switch (_route) {
      case 'proxy':
        return 'NAS 代理';
      case 'local':
        return '本地文件';
      case 'client':
        return '客户端直连';
      case 'direct':
      default:
        return '直连 CDN';
    }
  }

  bool get _isManualRoute => _route == 'direct' || _route == 'proxy' || _route == 'client';

  /// 与详情页一致：线路 id 优先（lineId，兼容旧调用方的 epid 语义）→ 单集 epid → 单集 id。
  String get _lineId => widget.lineId.isNotEmpty ? widget.lineId : widget.epid;

  Episode? _episodeAt(int ep) {
    for (var i = 0; i < widget.episodes.length; i++) {
      final e = widget.episodes[i];
      final no = e.ep > 0 ? e.ep : i + 1;
      if (no == ep) return e;
    }
    return null;
  }

  String _epidForEpisode(Episode? ep, int epNo) {
    final found = ep ?? _episodeAt(epNo);
    if (found == null) return _lineId;
    return found.playEpid(lineId: _lineId, pageId: widget.id);
  }

  String? _epidOrNull(Episode? ep, int epNo) {
    final v = _epidForEpisode(ep, epNo);
    return v.isEmpty ? null : v;
  }

  String _coverForEpisode(Episode? ep) {
    final c = ep?.cover ?? '';
    if (c.trim().isNotEmpty) return c.trim();
    return widget.cover;
  }

  /// 按手动线路偏好调用 playInfo（direct=直连CDN / client=客户端直连 / proxy=NAS 代理）。
  /// [preferRoute]：同源上次成功线路，直接复用不重测速；失败由 playInfo 内部回退排序逻辑。
  Future<PlayInfo> _playInfoFor({required int ep, String? epid, required String? manual, String? preferRoute, bool forceRefresh = false}) =>
      MediaHubApi.instance.playInfo(widget.src, widget.id,
          ep: ep,
          epid: epid,
          forceProxy: manual == 'proxy',
          forceDirect: manual == 'direct',
          forceClient: manual == 'client',
          preferRoute: manual == null ? preferRoute : null,
          forceRefresh: forceRefresh);

  /// 单集播放地址解析：内嵌直链（caoliu 等）直接用原地址，其余按 playInfo 走服务端。
  Future<PlayInfo> _infoForEpisode(Episode? ep, int epNo, {String? manual, String? preferRoute, bool forceRefresh = false}) {
    final direct = ep?.directUrl.trim() ?? '';
    if (direct.isNotEmpty) return Future.value(PlayInfo(direct, const {}, 'direct'));
    return _playInfoFor(ep: epNo, epid: _epidOrNull(ep, epNo), manual: manual, preferRoute: preferRoute, forceRefresh: forceRefresh);
  }

  /// 播放成功写回该源上次成功线路（local 不记录，不影响本地直链）。
  Future<void> _rememberRoute(PlayInfo info) async {
    if (info.route == 'local') return;
    final line = widget.lineKey.isNotEmpty ? widget.lineKey : widget.lineId;
    await LastRouteStore.save(widget.src, route: info.route, line: line);
  }

  MhVideoController _makeController(String url, Map<String, String> headers) {
    final f = PlayerPage.debugControllerFactory;
    if (f != null) return f(url, headers, _decodePref);
    return MhVideoController.networkUrl(Uri.parse(url), httpHeaders: headers, decodePref: _decodePref);
  }

  Future<void> _initController(MhVideoController c) async {
    final hook = PlayerPage.debugInitializeHook;
    if (hook != null) {
      await hook(c);
      return;
    }
    await c.initialize();
  }

  String get _speedText => _speed == _speed.truncateToDouble() ? '${_speed.toInt()}×' : '$_speed×';

  int _epNoAt(int i) {
    final ep = widget.episodes[i];
    return ep.ep > 0 ? ep.ep : i + 1;
  }

  int get _curEpIndex {
    for (var i = 0; i < widget.episodes.length; i++) {
      if (_epNoAt(i) == _curEp) return i;
    }
    return -1;
  }

  Future<void> _switchEpisode(Episode ep) async {
    final targetEp = ep.ep > 0 ? ep.ep : 1;
    if (targetEp == _curEp || widget.src.isEmpty || widget.id.isEmpty) {
      setState(() => _epDrawerOpen = false);
      return;
    }
    final prevEp = _curEp;
    // 先保存旧分集独立进度
    if (_ready) {
      await PlaybackResume.save(widget.src, widget.id, _controller.value.position, ep: _curEp, force: true);
    }
    if (!mounted) return;
    // 立即进入过渡态：显示集号 loading，旧集画面保留到新集首帧 ready
    setState(() {
      _epDrawerOpen = false;
      _switchingRoute = true;
      _epSwitching = true;
      _pendingEp = targetEp;
      _nearEndPreloadedEp = null;
      _menuOpen = false;
      _completed = false;
      _advanced = false;
    });
    final t0 = DateTime.now();
    MhVideoController? nextCtrl;
    try {
      final manual = _manualPref ?? await RoutePrefs.manualVideo(widget.src);
      final last = manual == null ? await LastRouteStore.get(widget.src) : null;
      final savedSec = await PlaybackResume.load(widget.src, widget.id, ep: targetEp);
      PlayInfo info = const PlayInfo('', {}, 'proxy');
      Object? lastErr;
      // 有些源（ht 等）直链签名/CDN 域名寿命短，预取缓存可能已失效：初始化失败时强制刷新一次
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          info = await _infoForEpisode(ep, targetEp,
              manual: manual, preferRoute: last?.route, forceRefresh: attempt > 0);
          final c = _makeController(info.url, info.headers);
          await _initController(c);
          await c.setVolume(_volume);
          await c.setMuted(_muted);
          await c.setPlaybackSpeed(_speed);
          if (savedSec > 3) await c.seekTo(Duration(seconds: savedSec));
          nextCtrl = c;
          break;
        } catch (e) {
          lastErr = e;
          try {
            await nextCtrl?.dispose();
          } catch (_) {}
          nextCtrl = null;
          if (attempt == 1 || ep.directUrl.trim().isNotEmpty) rethrow;
        }
      }
      if (nextCtrl == null) throw lastErr ?? StateError('switch failed');
      unawaited(_rememberRoute(info));
      final oldCtrl = _controller;
      final ownedOld = _ownsController;
      // 新集已 ready：暂停旧集（保留画面），再起播新集并替换，避免双音轨
      if (oldCtrl.value.isPlaying) {
        try { await oldCtrl.pause(); } catch (_) {}
      }
      await _playRespectingPrivacy(nextCtrl);
      if (!mounted) {
        await nextCtrl.dispose();
        return;
      }
      oldCtrl.removeListener(_onTick);
      if (ownedOld) await oldCtrl.dispose();
      _controller = nextCtrl;
      _ownsController = true;
      _controller.addListener(_onTick);
      MediaHubApi.instance.reportRoute(widget.src, 'video', info.route,
          DateTime.now().difference(t0).inMilliseconds, true,
          extra: {'kernel': nextCtrl.kernel, 'page': 'player_switch'});
      if (nextCtrl.degraded) _degradeToast(nextCtrl);
      setState(() {
        _curEp = targetEp;
        _epRange = ((targetEp - 1) ~/ 24).clamp(0, 999);
        _route = info.route;
        _ready = true;
        _playing = !Privacy.enabled.value;
        _error = false;
        _switchingRoute = false;
        _epSwitching = false;
      });
      _awaitingStartHide = true;
      _lastPos = Duration.zero;
      _recordHistory(ep: targetEp);
      _prefetchNext(targetEp);
    } catch (e) {
      try { await nextCtrl?.dispose(); } catch (_) {}
      if (widget.src.isNotEmpty && widget.id.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, false, extra: {'page': 'player_switch'});
      }
      if (!mounted) return;
      setState(() {
        _switchingRoute = false;
        _epSwitching = false;
        _pendingEp = prevEp;
        _curEp = prevEp;
      });
      // 切集失败：恢复上一集（画面/进度未销毁）并提示（带具体原因）
      if (_controller.value.isInitialized && !_controller.value.isPlaying) {
        try { await _playRespectingPrivacy(_controller); } catch (_) {}
      }
      final why = e is PlayResolveException
          ? (e.notice.isNotEmpty ? e.notice : playReasonNotice(e.reason))
          : (e is TimeoutException ? reasonNotice('timeout') : '$e');
      _toast('第 $targetEp 集切换失败：$why，已恢复第 $prevEp 集');
      _scheduleHide();
    }
  }

  Future<void> _stepEpisode(int delta) async {
    if (widget.episodes.isEmpty) return;
    final idx = _curEpIndex;
    if (idx < 0) return;
    final next = idx + delta;
    if (next < 0 || next >= widget.episodes.length) return;
    await _switchEpisode(widget.episodes[next]);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Privacy.enabled.addListener(_onPrivacyChanged);
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 倍速/解码/字幕样式/音量/连播/全局静音 读取持久化偏好（同步静态值，未 load 过则用默认）
    _speed = PlaybackSettings.speed;
    _decodePref = PlaybackSettings.decode;
    _volume = PlaybackSettings.volume;
    _autoNext = PlaybackSettings.autoNext;
    _muted = PlaybackSettings.muted;
    PlaybackSettings.mutedNotifier.addListener(_onGlobalMuteChanged);
    // 启动时 main() 已 load 过；冷启未 load 时异步补一次（不阻塞首帧）
    PlaybackSettings.ensureLoaded();
    _route = widget.route;
    _url = widget.url;
    _headers = widget.headers;
    _curEp = widget.initialEp > 0 ? widget.initialEp : 1;
    _epRange = ((_curEp - 1) ~/ 24).clamp(0, 999);
    if (widget.src.isNotEmpty) {
      RoutePrefs.manualVideo(widget.src).then((v) {
        if (mounted) setState(() => _manualPref = v);
      });
    }
    final shared = widget.controller;
    if (shared != null && shared.value.isInitialized) {
      _controller = shared;
      _ownsController = false;
      // 与全局静音状态对齐（从 FeedView 进入时通常已一致）。
      unawaited(shared.setMuted(_muted).catchError((_) {}));
      _ready = true;
      _playing = shared.value.isPlaying && !Privacy.enabled.value;
      _controller.addListener(_onTick);
      unawaited(_playRespectingPrivacy(shared));
      _recordHistory();
      _awaitingStartHide = true;
      _lastPos = _controller.value.position;
    } else if (_url.isEmpty && widget.src.isNotEmpty && widget.id.isNotEmpty) {
      // v4.4: 详情页点播放立即进入播放器，playInfo/线路解析放到页内 loading 态完成
      _controller = MhVideoController.networkUrl(Uri.parse('https://pending.invalid/placeholder.m3u8'), decodePref: _decodePref);
      _ownsController = true;
      _resolving = true;
      _resolveAndStart();
    } else {
      _controller = shared ?? _makeController(_url, _headers);
      _ownsController = shared == null;
      _controller.addListener(_onTick);
      _startPlayback(_controller);
    }
    if (widget.src == 'av' && widget.id.isNotEmpty) {
      MediaHubApi.instance.avSubtitles(widget.id).then((cues) {
        if (mounted) _cues = cues;
      });
    }
    _syncProgressTicker();
  }

  // ---- v5.6: 播放进度定期刷新（修复进度条/时间在播放中冻结）----

  void _startProgressTicker() {
    if (_progressTimer != null) return;
    _progressTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      // 仅播放态 + 前台 + 控制条可见时刷新；拖动/暂停/错误/解析中跳过
      if (!_foreground || !_playing || _seeking || _error || _resolving || !_ready) return;
      if (!_showOverlay || Privacy.enabled.value) return;
      final v = _controller.value;
      // 位置/时长未变化不重建（pumpAndSettle 友好，也避免暂停边缘空转）
      if (v.position == _builtPos && v.duration == _builtDur) return;
      setState(() {});
    });
  }

  void _stopProgressTicker() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  void _syncProgressTicker() {
    final need = mounted && _foreground && _playing && !_seeking && !Privacy.enabled.value;
    if (need) {
      _startProgressTicker();
    } else {
      _stopProgressTicker();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _stopProgressTicker();
    } else if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _syncProgressTicker();
    }
  }

  // ---- v5.6: 隐私蒙眼（暂停 + 模糊封面提示，关闭后恢复原播放状态）----

  // ---- v5.13: 全局静音（PlaybackSettings.mutedNotifier 同步 FeedView/PlayerPage）----

  void _onGlobalMuteChanged() {
    if (!mounted) return;
    final v = PlaybackSettings.muted;
    _muted = v;
    unawaited(_controller.setMuted(v).catchError((_) {}));
    setState(() {});
  }

  Future<void> _toggleMute() async {
    final next = !PlaybackSettings.muted;
    await PlaybackSettings.setMuted(next);
    _scheduleHide();
  }

  void _onPrivacyChanged() {
    if (!mounted) return;
    if (Privacy.enabled.value) {
      final playing = _controller.value.isPlaying || _playing;
      _resumeAfterPrivacy = playing;
      _stopProgressTicker();
      if (playing) {
        unawaited(() async {
          try { await _controller.pause(); } catch (_) {}
        }());
      }
      setState(() {});
      return;
    }
    final resume = _resumeAfterPrivacy;
    _resumeAfterPrivacy = false;
    if (resume && _ready && !_error && !_resolving) {
      _lastPos = _controller.value.position;
      _awaitingStartHide = true;
      _syncProgressTicker();
      unawaited(() async {
        try { await _controller.play(); } catch (_) {}
      }());
    }
    setState(() {});
  }

  /// 起播/切集时尊重蒙眼状态：开启蒙眼时保持暂停。
  /// 注意：不在这里改写 _resumeAfterPrivacy —— 该标志只记录“蒙眼从关→开”那一刻的真实播放状态，
  /// 切集/重试/失败恢复不得把它改成 true，否则关闭蒙眼会自动播放。
  Future<void> _playRespectingPrivacy(MhVideoController c) async {
    if (Privacy.enabled.value) {
      try { await c.pause(); } catch (_) {}
      return;
    }
    await c.play();
  }

  Future<void> _afterReady(MhVideoController c) async {
    if (!mounted) return;
    Duration startPos = widget.initialPosition;
    if (startPos.inSeconds <= 2 && widget.src.isNotEmpty && widget.id.isNotEmpty) {
      startPos = Duration(seconds: await PlaybackResume.load(widget.src, widget.id, ep: _curEp));
    }
    if (startPos.inSeconds > 2 && c.value.duration.inSeconds > startPos.inSeconds + 2) {
      await c.seekTo(startPos);
    }
    await c.setVolume(_volume);
    await c.setMuted(_muted);
    if (_speed != 1.0) await c.setPlaybackSpeed(_speed);
    await _playRespectingPrivacy(c);
    _recordHistory();
    if (!mounted) return;
    setState(() {
      _ready = true;
      _playing = !Privacy.enabled.value;
      _error = false;
      _completed = false;
      _advanced = false;
    });
    _awaitingStartHide = true;
    _lastPos = c.value.position;
    _nearEndPreloadedEp = null;
    _syncProgressTicker();
    _prefetchNext(_curEp);
  }

  /// 观看记录上报（fire-and-forget，失败静默不阻塞播放）。
  void _recordHistory({int? ep}) {
    if (widget.src.isEmpty || widget.id.isEmpty) return;
    final usedEp = ep ?? _curEp;
    MediaHubApi.instance.historyAdd(
      src: widget.src,
      id: widget.id,
      title: widget.title,
      cover: _coverForEpisode(_episodeAt(usedEp)),
      ep: usedEp,
      kind: 'video',
    );
  }

  /// 预热下一集：只取 playInfo（命中客户端 LRU，后续切集不再等解析），并 HEAD 预热首片；失败静默忽略。
  /// 带宽占用可忽略（一次小 JSON 请求），不预拉 m3u8 分片。
  void _prefetchNext(int fromEp) {
    if (!_autoNext || widget.src.isEmpty || widget.id.isEmpty || widget.src == 'av') return;
    final idx = _curEpIndex;
    if (idx < 0 || idx + 1 >= widget.episodes.length) return;
    final nextEp = _epNoAt(idx + 1);
    if (_prefetchedEp == nextEp) return;
    _prefetchedEp = nextEp;
    final manual = _manualPref;
    unawaited(() async {
      try {
        final last = manual == null ? await LastRouteStore.get(widget.src) : null;
        final info = await _infoForEpisode(widget.episodes[idx + 1], nextEp, manual: manual, preferRoute: last?.route);
        if (!mounted) return;
        if (PlayerPage.debugControllerFactory == null && LocalHlsProxy.isHeadProbeCandidate(info.url)) {
          await LocalHlsProxy.instance.headProbe(info.url, info.headers);
        }
      } catch (_) {}
    }());
  }

  /// v5.9: 当前集进度剩余不足 10%（已播 ≥90%）时后台预加载下一集播放信息/地址。
  /// 同一集只触发一次；不打断当前播放、不自动切换；失败静默；最后一集/本地/无下一集不动作。
  void _maybePreloadNextNearEnd({required Duration pos, required Duration dur}) {
    if (!_ready || _switchingRoute || _error) return;
    if (dur <= Duration.zero || pos <= Duration.zero) return;
    if (pos.inMilliseconds * 10 < dur.inMilliseconds * 9) return;
    if (widget.src.isEmpty || widget.id.isEmpty || widget.src == 'av') return;
    if (_route == 'local') return;
    if (_nearEndPreloadedEp == _curEp) return;
    final idx = _curEpIndex;
    if (idx < 0 || idx + 1 >= widget.episodes.length) return;
    final next = widget.episodes[idx + 1];
    final nextEp = _epNoAt(idx + 1);
    if (next.directUrl.isNotEmpty && !next.directUrl.startsWith('http')) return;
    _nearEndPreloadedEp = _curEp;
    PlayerPage.debugNearEndPreloads++;
    final manual = _manualPref;
    unawaited(() async {
      try {
        final last = manual == null ? await LastRouteStore.get(widget.src) : null;
        if (!mounted) return;
        final info = await _infoForEpisode(next, nextEp, manual: manual, preferRoute: last?.route);
        if (PlayerPage.debugControllerFactory == null && LocalHlsProxy.isHeadProbeCandidate(info.url)) {
          await LocalHlsProxy.instance.headProbe(info.url, info.headers);
        }
      } catch (_) {
        // 静默失败：不影响当前播放，切下一集时仍可正常加载
      }
    }());
  }

  void _degradeToast(MhVideoController c) {
    final wanted = PlaybackSettings.decodeLabel(_decodePref);
    final actual = c.kernel == 'av' ? '硬解' : '软解';
    _toast('$wanted失败，已自动降级$actual');
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 12)),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 1600),
      backgroundColor: const Color(0xE61B1D29),
    ));
  }

  /// 页内解析：playInfo（命中短 TTL 缓存则秒开）→ 建控制器 → 起播；失败停留在播放器错误态。
  Future<void> _resolveAndStart({bool retry = false}) async {
    if (!mounted) return;
    setState(() {
      _resolving = true;
      _resolveError = false;
      _resolveNotice = '';
      _error = false;
      _ready = false;
    });
    final t0 = DateTime.now();
    try {
      final manual = RoutePrefs.videoSync(widget.src) ?? await RoutePrefs.manualVideo(widget.src);
      _manualPref = manual;
      final last = manual == null ? await LastRouteStore.get(widget.src) : null;
      final info = await _infoForEpisode(_episodeAt(_curEp), _curEp, manual: manual, preferRoute: manual == null ? last?.route : null);
      if (!mounted) return;
      _url = info.url;
      _headers = info.headers;
      _route = info.route;
      unawaited(_rememberRoute(info));
      MediaHubApi.instance.reportRoute(widget.src, 'video', info.route,
          DateTime.now().difference(t0).inMilliseconds, true,
          extra: {'page': retry ? 'player_resolve_retry' : 'player_detail_open'});
      final old = _controller;
      final ownedOld = _ownsController;
      old.removeListener(_onTick);
      final n = _makeController(_url, _headers);
      _controller = n;
      _ownsController = true;
      n.addListener(_onTick);
      if (ownedOld) {
        try { await old.dispose(); } catch (_) {}
      }
      if (!mounted) return;
      setState(() => _resolving = false);
      await _startPlayback(n);
    } catch (e) {
      if (widget.src.isNotEmpty && widget.id.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, false,
            extra: {'page': retry ? 'player_resolve_retry' : 'player_detail_open'});
      }
      if (!mounted) return;
      final _msg = e is PlayResolveException
          ? e.notice
          : (e is TimeoutException ? reasonNotice('timeout') : playReasonNotice(''));
      setState(() {
        _resolving = false;
        _resolveError = true;
        _resolveNotice = _msg;
        _error = true;
        _ready = false;
      });
    }
  }

  Future<void> _startPlayback(MhVideoController c) async {
    final t0 = DateTime.now();
    try {
      // v4.2: 起播前只做 HEAD 探测（本地直出流），不再通过 GET 试拉
      if (LocalHlsProxy.isHeadProbeCandidate(_url)) {
        await LocalHlsProxy.instance.headProbe(_url, _headers);
      }
      await _initController(c);
      if (widget.src.isNotEmpty && widget.id.isNotEmpty && _route.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, true,
            extra: {'kernel': c.kernel, 'open_ms': c.lastOpenMs, 'ready_ms': c.lastReadyMs, 'page': 'player'});
      }
      if (c.degraded) _degradeToast(c);
      await _afterReady(c);
    } catch (_) {
      if (!mounted) return;
      if (widget.src.isNotEmpty && widget.id.isNotEmpty && _route.isNotEmpty) {
        MediaHubApi.instance.reportRoute(widget.src, 'video', _route,
            DateTime.now().difference(t0).inMilliseconds, false, extra: {'page': 'player'});
      }
      // 直连播不动时自动回落到 NAS 代理；代理本身失败再报错。本地直链不注入代理。
      if (_route != 'proxy' && _route != 'local' && widget.src.isNotEmpty && widget.id.isNotEmpty) {
        if (!mounted) return;
        var fallback = MediaHubApi.playUrl(widget.src, widget.id, ep: _curEp);
        if (fallback.contains('/api/s/m3u8')) {
          // 走 m3u8 端点时必须显式 force_proxy=1，避免后端又分回直连形成死循环
          fallback = '$fallback${fallback.contains('?') ? '&' : '?'}force_proxy=1';
        }
        _route = 'proxy';
        _url = fallback;
        _headers = const {};
        try {
          await _openUrlOnController(c, fallback, const {});
          _controller = c;
          if (c.degraded) _degradeToast(c);
          await _afterReady(c);
          return;
        } catch (_) {}
        try { c.removeListener(_onTick); await c.dispose(); } catch (_) {}
        final n = _makeController(fallback, const {});
        _controller = n;
        n.addListener(_onTick);
        await _startPlayback(n);
        return;
      }
      // 两种解码内核都失败：给出可重试 / 换线的错误态
      setState(() {
        _error = true;
        _ready = false;
      });
    }
  }

  Future<void> _openUrlOnController(
      MhVideoController c, String url, Map<String, String> headers) async {
    final hook = PlayerPage.debugOpenUrlHook;
    if (hook != null) {
      await hook(c, url, headers);
      return;
    }
    await c.openUrl(url, newHeaders: headers);
  }

  /// 错误态重试：用当前解码偏好重建控制器，从头播放。
  Future<void> _retry() async {
    if (_switchingRoute) return;
    if (_url.isEmpty) {
      await _resolveAndStart(retry: true);
      return;
    }
    setState(() {
      _error = false;
      _resolveError = false;
      _switchingRoute = true;
    });
    final old = _controller;
    final owned = _ownsController;
    old.removeListener(_onTick);
    if (owned) {
      try { await old.dispose(); } catch (_) {}
    }
    final n = _makeController(_url, _headers);
    _controller = n;
    _ownsController = true;
    n.addListener(_onTick);
    if (mounted) setState(() => _switchingRoute = false);
    await _startPlayback(n);
  }

  /// 错误态换线：切到另一条播放线路（直连↔代理）再重试。
  Future<void> _retrySwitchRoute() async {
    if (_route == 'local') return; // 本地直链不切换代理/直连
    if (widget.src.isNotEmpty && widget.id.isNotEmpty) {
      final target = _route == 'proxy' ? 'direct' : 'proxy';
      await RoutePrefs.setManualVideo(widget.src, target);
      _manualPref = target;
      if (_url.isEmpty) {
        await _resolveAndStart(retry: true);
        return;
      }
      final info = await MediaHubApi.instance.playInfo(widget.src, widget.id,
          ep: _curEp, epid: _epidOrNull(_episodeAt(_curEp), _curEp),
          forceProxy: target == 'proxy', forceDirect: target == 'direct', forceClient: target == 'client');
      _url = info.url;
      _headers = info.headers;
      _route = info.route;
      unawaited(_rememberRoute(info));
    }
    await _retry();
  }

  Future<void> _seekTo(double ms) async {
    final d = _controller.value.duration.inMilliseconds;
    if (d <= 0) return;
    final target = ms.clamp(0, d).round();
    await _controller.seekTo(Duration(milliseconds: target));
    // v5.9: 用户拖动进度条到 ≥90% 也触发下一集预加载（一次性）
    _maybePreloadNextNearEnd(pos: Duration(milliseconds: target), dur: _controller.value.duration);
  }

  Future<void> _skipBy(int seconds) async {
    final d = _controller.value.duration;
    if (d <= Duration.zero) return;
    var target = _controller.value.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > d) target = d;
    await _controller.seekTo(target);
    _maybePreloadNextNearEnd(pos: target, dur: d);
    _scheduleHide();
  }

  void _onTick() {
    if (!mounted) return;
    final v = _controller.value;
    final p = v.isPlaying;
    final pos = v.position;
    final t = pos.inMilliseconds / 1000.0;
    // v5.9: 进度 ≥90%（剩余不足 10%）时后台预加载下一集（同一集一次，静默）
    _maybePreloadNextNearEnd(pos: pos, dur: v.duration);
    // 播完检测：completed 流 或 进度到达片尾（容差 400ms）
    final ended = v.completed ||
        (v.duration.inMilliseconds > 3000 &&
            pos.inMilliseconds >= v.duration.inMilliseconds - 400 &&
            !p);
    if (ended && _ready && !_completed && !_switchingRoute) {
      _handlePlaybackEnded();
    }
    if (widget.src.isNotEmpty && widget.id.isNotEmpty && pos.inSeconds > 0) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastSaveMs >= 1000) {
        _lastSaveMs = now;
        // v4.2: 进度按分集隔离落盘，换集不串进度
        PlaybackResume.save(widget.src, widget.id, pos, ep: _curEp);
      }
    }
    // v4.9: 起播后播放位置前进（首帧已渲染）立刻收起播放按钮/遮罩，不等定时器；暂停才显示
    var chromeChanged = false;
    if (p) {
      if (_awaitingStartHide && pos > _lastPos) {
        _awaitingStartHide = false;
        _hideTimer?.cancel();
        if (_showOverlay && !_menuOpen && !_epDrawerOpen && !_locked) {
          _showOverlay = false;
          chromeChanged = true;
        }
      }
    } else {
      _awaitingStartHide = false;
      if (_wasPlaying && !_showOverlay && !_locked) {
        _showOverlay = true;
        chromeChanged = true;
      }
    }
    _lastPos = pos;
    _wasPlaying = p;
    final nextCue = _subtitlesOn ? subtitleTextAt(_cues, t) : null;
    if (p != _playing || nextCue != _cueText || chromeChanged) {
      setState(() {
        _playing = p;
        _cueText = nextCue;
      });
    }
    _syncProgressTicker();
  }

  /// 播完事件：开启连播且还有下一集时自动切集，否则停留在片尾。
  Future<void> _handlePlaybackEnded() async {
    _completed = true;
    final idx = _curEpIndex;
    final canSwitch = widget.src.isNotEmpty && widget.id.isNotEmpty;
    if (_autoNext && canSwitch && idx >= 0 && idx + 1 < widget.episodes.length && !_switchingRoute) {
      _advanced = true;
      if (mounted) setState(() {});
      await _stepEpisode(1);
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _applySpeed(double v, {bool persist = true}) async {
    _speed = v;
    if (persist) await PlaybackSettings.setSpeed(v);
    try {
      if (!_boost) await _controller.setPlaybackSpeed(v);
    } catch (_) {}
    if (mounted) {
      setState(() {});
      _scheduleHide();
    }
  }

  /// 解码切换：持久化偏好，用新内核重建播放器并保持进度（失败保留旧控制器并提示）。
  Future<void> _applyDecode(String pref) async {
    if (!PlaybackSettings.decodeOptions.contains(pref)) return;
    if (pref == _decodePref) {
      setState(() => _menuOpen = false);
      return;
    }
    setState(() {
      _decodePref = pref;
      _menuOpen = false;
    });
    await PlaybackSettings.setDecode(pref);
    if (!_ownsController) {
      // 外部注入的控制器不归本页重建，仅记录偏好
      _toast('解码偏好已保存：${PlaybackSettings.decodeLabel(pref)}');
      return;
    }
    final pos = _controller.value.position;
    final wasPlaying = _controller.value.isPlaying || _playing;
    setState(() => _switchingRoute = true);
    final next = _makeController(_url, _headers);
    try {
      await next.initialize();
      await next.setVolume(_volume);
      await next.setMuted(_muted);
      await next.setPlaybackSpeed(_speed);
      if (pos.inMilliseconds > 0) await next.seekTo(pos);
      if (wasPlaying) await _playRespectingPrivacy(next);
      final oldCtrl = _controller;
      final ownedOld = _ownsController;
      if (!mounted) {
        await next.dispose();
        return;
      }
      oldCtrl.removeListener(_onTick);
      if (ownedOld) await oldCtrl.dispose();
      _controller = next;
      _ownsController = true;
      _controller.addListener(_onTick);
      if (mounted) {
        setState(() {
          _switchingRoute = false;
          _ready = true;
          _error = false;
          _completed = false;
          _advanced = false;
          if (!wasPlaying) _showOverlay = true;
        });
      }
      if (wasPlaying) {
        _awaitingStartHide = true;
        _lastPos = Duration.zero;
      }
      if (next.degraded) _degradeToast(next);
      _toast('已切换${PlaybackSettings.decodeLabel(pref)}（${next.kernel == 'av' ? 'AVPlayer' : 'libmpv'}）');
    } catch (_) {
      try { await next.dispose(); } catch (_) {}
      if (mounted) setState(() => _switchingRoute = false);
      _toast('${PlaybackSettings.decodeLabel(pref)}启动失败，可重试或换线');
    }
  }

  Future<void> _selectAudioTrack(MhAudioTrack t) async {
    final ok = await _controller.selectAudioTrack(t.id);
    if (ok) {
      if (mounted) setState(() {});
      _toast('已切换音轨：${t.label}');
    } else {
      _toast('当前内核不支持切换音轨');
    }
  }

  void _showHud(String text, {IconData? icon, int ms = 900}) {
    _hudTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _hud = text;
      _hudIcon = icon;
    });
    _hudTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted) {
        setState(() {
          _hud = null;
          _hudIcon = null;
        });
      }
    });
  }

  DateTime? _lastTapAt;
  Offset? _lastTapPos;

  /// 双击识别（手动计时，避免 GestureDetector.onDoubleTap 让子级点击延迟 300ms）。
  void _handleTapUp(TapUpDetails d) {
    final now = DateTime.now();
    final last = _lastTapAt;
    final lastPos = _lastTapPos;
    if (last != null &&
        lastPos != null &&
        now.difference(last) < const Duration(milliseconds: 320) &&
        (lastPos - d.localPosition).distance < 48) {
      _lastTapAt = null;
      _lastTapPos = null;
      _doubleTapAt(d.localPosition);
      return;
    }
    _lastTapAt = now;
    _lastTapPos = d.localPosition;
  }

  void _doubleTapAt(Offset pos) {
    if (_locked || !_ready) return;
    final forward = pos.dx >= MediaQuery.of(context).size.width / 2;
    _skipBy(forward ? 10 : -10);
    _showHud(
      forward ? '快进 10 秒' : '快退 10 秒',
      icon: forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
    );
  }

  // ---- 长按 2x 倍速 ----
  void _beginBoost() {
    if (_boost || _locked || !_ready) return;
    _boost = true;
    _boostPrevSpeed = _speed;
    try { _controller.setPlaybackSpeed(2.0); } catch (_) {}
    _showHud('长按 2x 倍速播放中', icon: Icons.fast_forward_rounded, ms: 60000);
  }

  void _endBoost() {
    if (!_boost) return;
    _boost = false;
    try { _controller.setPlaybackSpeed(_boostPrevSpeed); } catch (_) {}
    _showHud('${_speedText} 倍速', ms: 600);
  }

  // ---- iOS 手势：底部进度条带内横滑 seek；其余区域右滑/下滑退出 ----
  bool _inSeekBand(Offset global) {
    final ctx = _progressBandKey.currentContext;
    if (ctx == null) return false;
    final box = ctx.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final origin = box.localToGlobal(Offset.zero);
    final rect = Rect.fromLTWH(origin.dx, origin.dy, box.size.width, box.size.height).inflate(60);
    return rect.contains(global);
  }

  void _onPanStart(DragStartDetails d) {
    if (_locked || _epDrawerOpen || _menuOpen) return;
    _panDx = 0;
    _panDy = 0;
    _panExitArmed = false;
    _panInSeekBand = _inSeekBand(d.globalPosition) &&
        _ready &&
        _controller.value.duration.inMilliseconds > 0;
    if (_panInSeekBand) {
      _dragSeeking = true;
      _dragSeekSec = 0;
      _hideTimer?.cancel();
    }
  }

  void _onPanUpdate(DragUpdateDetails d) {
    if (_panInSeekBand) {
      if (!_dragSeeking) return;
      final w = MediaQuery.of(context).size.width;
      if (w <= 0) return;
      // 整屏宽度 ≈ 90 秒，手感适中
      _dragSeekSec += d.delta.dx / w * 90;
      final target = _clampTarget(_controller.value.position.inMilliseconds + (_dragSeekSec * 1000).round());
      final sec = _dragSeekSec.round();
      _showHud(
        '${sec >= 0 ? '快进' : '快退'} ${sec.abs()} 秒 → ${_fmt(Duration(milliseconds: target))}',
        icon: sec >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
        ms: 5000,
      );
      return;
    }
    if (_panExitArmed) return;
    _panDx += d.delta.dx;
    _panDy += d.delta.dy;
    final right = _panDx > 80 && _panDx > _panDy.abs() * 1.2;
    final down = _panDy > 110 && _panDy > _panDx.abs() * 1.2;
    if (right || down) {
      _panExitArmed = true;
      _showHud('松手返回', icon: right ? Icons.swipe_right_rounded : Icons.swipe_down_rounded, ms: 2000);
    }
  }

  Future<void> _onPanEnd(DragEndDetails d) async {
    if (_panInSeekBand) {
      _panInSeekBand = false;
      if (!_dragSeeking) return;
      _dragSeeking = false;
      final sec = _dragSeekSec.round();
      _dragSeekSec = 0;
      if (sec.abs() >= 1) {
        await _skipBy(sec);
        _showHud(
          '${sec >= 0 ? '快进' : '快退'} ${sec.abs()} 秒',
          icon: sec >= 0 ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
          ms: 700,
        );
      } else {
        _hudTimer?.cancel();
        if (mounted) setState(() => _hud = null);
      }
      _scheduleHide();
      return;
    }
    if (_panExitArmed || _shouldExitByVelocity(d)) {
      _panDx = 0;
      _panDy = 0;
      _panExitArmed = false;
      await _close();
      return;
    }
    _panDx = 0;
    _panDy = 0;
    _panExitArmed = false;
  }

  bool _shouldExitByVelocity(DragEndDetails d) {
    final vx = d.velocity.pixelsPerSecond.dx;
    final vy = d.velocity.pixelsPerSecond.dy;
    final right = (_panDx > 90 || (vx > 700 && _panDx > 50)) && _panDx > _panDy.abs() * 1.2;
    final down = (_panDy > 130 || (vy > 800 && _panDy > 60)) && _panDy > _panDx.abs() * 1.2;
    return right || down;
  }

  void _onPanCancel() {
    _panInSeekBand = false;
    _dragSeeking = false;
    _dragSeekSec = 0;
    _panDx = 0;
    _panDy = 0;
    _panExitArmed = false;
  }

  int _clampTarget(int ms) {
    final d = _controller.value.duration.inMilliseconds;
    if (d <= 0) return ms < 0 ? 0 : ms;
    return ms.clamp(0, d);
  }

  void _toggleMenu() {
    if (_locked) return;
    setState(() {
      _menuOpen = !_menuOpen;
      if (_menuOpen) _showOverlay = true;
    });
    if (_menuOpen) {
      _hideTimer?.cancel();
    } else {
      _scheduleHide();
    }
  }

  void _toggleOrientation() {
    final landscape = _isLandscape;
    SystemChrome.setPreferredOrientations(landscape
        ? const [DeviceOrientation.portraitUp]
        : const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showOverlay = false);
    });
  }

  void _toggleOverlay() {
    if (_locked) return;
    setState(() {
      _showOverlay = !_showOverlay;
      if (!_showOverlay) _menuOpen = false;
    });
    if (_showOverlay) {
      _scheduleHide();
    } else {
      _hideTimer?.cancel();
    }
  }

  Future<void> _close() async {
    if (widget.src.isNotEmpty && widget.id.isNotEmpty && _ready) {
      await PlaybackResume.save(widget.src, widget.id, _controller.value.position, ep: _curEp, force: true);
    }
    await _controller.pause();
    if (!mounted) return;
    Navigator.of(context).maybePop({
      'route': _route,
      'ep': _curEp,
      'completed': _completed,
      'advanced': _advanced,
    });
  }

  Future<void> _openRouteSheet() async {
    if (_switchingRoute || widget.src.isEmpty || widget.id.isEmpty) return;
    final current = _manualPref; // null = 自动
    // v5.0: 本地直链（route=local）只展示「本地」，不可手动切换。
    if (_route == 'local') {
      await showModalBottomSheet<String>(
        context: context,
        backgroundColor: const Color(0xFF101218),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
                child: Row(
                  children: [
                    const Text('播放线路', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Text('当前：$_routeText', style: const TextStyle(color: Colors.white54, fontSize: 11)),
                  ],
                ),
              ),
              _routeOptionRow(ctx, value: 'local', label: '本地', desc: '已命中本地文件，直链播放，不可手动切换', selected: true, enabled: false),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      return;
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF101218),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
              child: Row(
                children: [
                  const Text('播放线路', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  Text('当前：$_routeText', style: const TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              ),
            ),
            _routeOptionRow(ctx, value: 'auto', label: '自动（推荐）', desc: '按当前网络自动选择最优线路', selected: current == null),
            _routeOptionRow(ctx, value: 'direct', label: '直连 CDN', desc: '手机直接连 CDN，不占 NAS 带宽', selected: current == 'direct'),
            if (ClientResolver.instance.supports(widget.src))
              _routeOptionRow(ctx, value: 'client', label: '客户端直连', desc: '在手机上按规则解析出 CDN 直链，不经过 NAS 解析', selected: current == 'client'),
            _routeOptionRow(ctx, value: 'proxy', label: 'NAS 代理', desc: '经 NAS 代理转发，兼容性最好', selected: current == 'proxy'),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await _selectRoute(picked == 'auto' ? null : picked);
  }

  Widget _routeOptionRow(BuildContext ctx, {required String value, required String label, required String desc, required bool selected, bool enabled = true}) {
    return InkWell(
      key: ValueKey('route-opt-$value'),
      onTap: enabled ? () => Navigator.pop(ctx, value) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: TextStyle(color: selected ? AppColors.accent : Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(desc, style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ],
              ),
            ),
            if (selected) const Icon(Icons.check_rounded, color: AppColors.accent, size: 18),
          ],
        ),
      ),
    );
  }

  /// 手动切换线路：写偏好 → 重新解析 → 新控制器就绪后替换；失败回退旧线路并恢复偏好。
  Future<void> _selectRoute(String? target) async {
    if (_switchingRoute || widget.src.isEmpty || widget.id.isEmpty) return;
    if (_route == 'local') return; // 本地直链不可手动改线路
    if (target == 'client' && !ClientResolver.instance.supports(widget.src)) {
      // 规则可能已卸载/该源不支持端侧解析：直接提示，不调用 playInfo 也不写偏好
      _toast('该源不支持客户端直连');
      return;
    }
    final prevPref = _manualPref;
    final prevRoute = _route;
    if (target == prevPref) return;
    final pos = _ready ? _controller.value.position : Duration.zero;
    final wasPlaying = _controller.value.isPlaying || _playing;
    setState(() => _switchingRoute = true);
    MhVideoController? next;
    try {
      await RoutePrefs.setManualVideo(widget.src, target);
      _manualPref = target;
      final info = await MediaHubApi.instance.playInfo(widget.src, widget.id,
          ep: _curEp,
          epid: _epidOrNull(_episodeAt(_curEp), _curEp),
          forceProxy: target == 'proxy',
          forceDirect: target == 'direct',
          forceClient: target == 'client');
      next = _makeController(info.url, info.headers);
      await _initController(next);
      await next.setVolume(_volume);
      await next.setMuted(_muted);
      await next.setPlaybackSpeed(_speed);
      if (pos.inMilliseconds > 0) await next.seekTo(pos);
      final oldCtrl = _controller;
      final ownedOld = _ownsController;
      if (oldCtrl.value.isPlaying) {
        try { await oldCtrl.pause(); } catch (_) {}
      }
      if (wasPlaying) await _playRespectingPrivacy(next);
      if (!mounted) {
        await next.dispose();
        return;
      }
      oldCtrl.removeListener(_onTick);
      if (ownedOld) await oldCtrl.dispose();
      _controller = next;
      _ownsController = true;
      _controller.addListener(_onTick);
      unawaited(_rememberRoute(info));
      setState(() {
        _url = info.url;
        _headers = info.headers;
        _route = info.route;
        _ready = true;
        _error = false;
        _resolveError = false;
        _switchingRoute = false;
        if (!wasPlaying) _showOverlay = true;
      });
      if (wasPlaying) {
        _awaitingStartHide = true;
        _lastPos = Duration.zero;
      }
      _toast('已切换到$_routeText线路');
    } catch (_) {
      try { await next?.dispose(); } catch (_) {}
      await RoutePrefs.setManualVideo(widget.src, prevPref);
      _manualPref = prevPref;
      _route = prevRoute;
      if (!mounted) return;
      setState(() => _switchingRoute = false);
      if (wasPlaying && _controller.value.isInitialized) {
        try { await _playRespectingPrivacy(_controller); } catch (_) {}
      }
      _toast('线路切换失败，已恢复$_routeText');
      _scheduleHide();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Privacy.enabled.removeListener(_onPrivacyChanged);
    PlaybackSettings.mutedNotifier.removeListener(_onGlobalMuteChanged);
    _hideTimer?.cancel();
    _hudTimer?.cancel();
    _stopProgressTicker();
    _controller.removeListener(_onTick);
    if (_ownsController) _controller.dispose();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _controller.value;
    _builtPos = v.position;
    _builtDur = v.duration;
    final pad = MediaQuery.of(context).padding;
    final land = _isLandscape;
    final showChrome = _showOverlay && !_locked;
    return Scaffold(
      backgroundColor: const Color(0xFF050507),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleOverlay,
        onTapUp: _handleTapUp,
        onLongPressStart: (_) => _beginBoost(),
        onLongPressEnd: (_) => _endBoost(),
        onLongPressCancel: _endBoost,
        onPanStart: _onPanStart,
        onPanUpdate: _onPanUpdate,
        onPanEnd: _onPanEnd,
        onPanCancel: _onPanCancel,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 播放画面
            Center(
              child: _resolving
                  ? _loadingSkeleton(resolving: true)
                  : _error
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline_rounded, color: Colors.white54, size: 40),
                            const SizedBox(height: 10),
                            Text(_resolveError ? (_resolveNotice.isNotEmpty ? _resolveNotice : '播放地址解析失败，请重试或换线路') : '播放失败，稍后重试',
                                style: const TextStyle(color: Colors.white70, fontSize: 13)),
                            const SizedBox(height: 12),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _softPillAction('重试', _retry, key: const ValueKey('player-retry')),
                                const SizedBox(width: 8),
                                _softPillAction('换一条线路', _retrySwitchRoute, key: const ValueKey('player-switch-route')),
                              ],
                            ),
                          ],
                        )
                      : !_ready
                          ? _loadingSkeleton(resolving: false)
                          : ValueListenableBuilder<bool>(
                              valueListenable: Privacy.enabled,
                              builder: (_, priv, __) => priv
                                  ? _privacyCover()
                                  : PrivacyVideo(
                                      child: AspectRatio(
                                        aspectRatio: v.aspectRatio > 0 ? v.aspectRatio : 16 / 9,
                                        child: _controller.buildVideo(),
                                      ),
                                    ),
                            ),
            ),
            // v5.9: 切集过渡改为局部小胶囊提示（绝不遮挡当前播放画面；旧集继续播到新集就绪再切换）
            Positioned(
              left: 0,
              right: 0,
              bottom: pad.bottom + (land ? 74 : 112),
              child: IgnorePointer(
                child: Center(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    child: _epSwitching
                        ? Container(
                            key: const ValueKey('player-ep-loading'),
                            padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
                            decoration: BoxDecoration(
                              color: const Color(0xCC101219),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: const Color(0x33FFFFFF)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: SizedBox(
                                    width: 26,
                                    height: 26,
                                    child: _epCoverThumb(_coverForEpisode(_episodeAt(_pendingEp))),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const CupertinoActivityIndicator(radius: 7, color: Colors.white70),
                                const SizedBox(width: 6),
                                Text('正在加载第 $_pendingEp 集…',
                                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                              ],
                            ),
                          )
                        : const SizedBox.shrink(key: ValueKey('player-ep-idle')),
                  ),
                ),
              ),
            ),
            // 上下压暗渐变（设计稿 cinema 蒙层）
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: showChrome ? 1 : 0,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0, .27, .49, 1],
                        colors: [
                          const Color(0xFF03100A).withValues(alpha: .72),
                          Colors.transparent,
                          Colors.transparent,
                          const Color(0xFF02090B).withValues(alpha: .91),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 顶部：返回 · 标题 · 线路 · 锁屏 · 蒙眼
            Positioned(
              left: pad.left + (land ? 22 : 12),
              right: pad.right + (land ? 22 : 12),
              top: pad.top + (land ? 8 : 10),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: _locked || _showOverlay ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !(_locked || _showOverlay),
                  child: Row(
                    children: [
                      _topRound(Icons.arrow_back_ios_new_rounded, _close),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            shadows: [Shadow(color: Color(0x55000000), blurRadius: 4)],
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: GestureDetector(
                          key: const ValueKey('player-route-pill'),
                          behavior: HitTestBehavior.opaque,
                          onTap: _switchingRoute ? null : _openRouteSheet,
                          child: _softPill(
                            _switchingRoute ? '切换中…' : '线路 · $_routeText${_isManualRoute ? ' ⇄' : ''}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _topRound(
                        _menuOpen ? Icons.close_rounded : Icons.tune_rounded,
                        _toggleMenu,
                        key: const ValueKey('player-menu-btn'),
                      ),
                      const SizedBox(width: 2),
                      _topRound(_locked ? Icons.lock_rounded : Icons.lock_open_rounded, () {
                        setState(() => _locked = !_locked);
                        if (!_locked) _scheduleHide();
                      }),
                      const SizedBox(width: 2),
                      const SizedBox(width: 40, height: 40, child: PrivacyEyeButton(dark: true)),
                    ],
                  ),
                ),
              ),
            ),
            // 中部：快退 10s · 播放/暂停 · 快进 10s
            Center(
              child: AnimatedOpacity(
                key: const ValueKey('player-center-transport'),
                duration: const Duration(milliseconds: 180),
                opacity: showChrome && _ready ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !showChrome || !_ready,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _stepButton(Icons.replay_10_rounded, '快退 10 秒', () => _skipBy(-10), land),
                      SizedBox(width: land ? 27 : 22),
                      _transportPlay(),
                      SizedBox(width: land ? 27 : 22),
                      _stepButton(Icons.forward_10_rounded, '快进 10 秒', () => _skipBy(10), land),
                    ],
                  ),
                ),
              ),
            ),
            // 底部进度条与控制条
            Positioned(
              left: pad.left + (land ? 36 : 19),
              right: pad.right + (land ? 36 : 19),
              bottom: pad.bottom + (land ? 9 : 24),
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: showChrome ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !showChrome,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // aux：静音 · 旋转
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          _iconGlass(
                            _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                            () => unawaited(_toggleMute()),
                          ),
                          const SizedBox(width: 6),
                          _iconGlass(
                            land ? Icons.stay_current_portrait_rounded : Icons.screen_rotation_rounded,
                            _toggleOrientation,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // 时间轴（进度条上下 60px 带为 seek 手势区）
                      KeyedSubtree(
                        key: _progressBandKey,
                        child: Row(
                        children: [
                          Text(_fmt(v.position), style: _timeStyle),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2.5,
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                                activeTrackColor: AppColors.accent,
                                inactiveTrackColor: const Color(0x33FFFFFF),
                                thumbColor: Colors.white,
                                overlayColor: AppColors.accent.withValues(alpha: .22),
                              ),
                              child: Slider(
                                value: (_seeking ? _seekValue : v.position.inMilliseconds.toDouble())
                                    .clamp(0, v.duration.inMilliseconds > 0 ? v.duration.inMilliseconds.toDouble() : 1),
                                max: (v.duration.inMilliseconds > 0 ? v.duration.inMilliseconds.toDouble() : 1),
                                onChangeStart: (x) {
                                  setState(() { _seeking = true; _seekValue = x; });
                                  _hideTimer?.cancel();
                                  _stopProgressTicker();
                                },
                                onChanged: (x) => setState(() => _seekValue = x),
                                onChangeEnd: (x) async {
                                  await _seekTo(x);
                                  if (mounted) setState(() => _seeking = false);
                                  _syncProgressTicker();
                                  _scheduleHide();
                                },
                              ),
                            ),
                          ),
                          Text(_fmt(v.duration), style: _timeStyle),
                        ],
                      ),
                      ),
                      const SizedBox(height: 2),
                      // deck：多集时显示 上一集 · 选集 · 下一集（单集不显示选集/切换控件）
                      Row(
                        mainAxisAlignment: land ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
                        children: [
                          if (widget.episodes.length > 1) ...[
                            _deckText('上一集', () => _stepEpisode(-1)),
                            SizedBox(width: land ? 14 : 2),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => _epDrawerOpen = !_epDrawerOpen),
                              child: _softPill('选集 $_curEp/${widget.episodes.length}'),
                            ),
                            SizedBox(width: land ? 14 : 2),
                            _deckText('下一集', () => _stepEpisode(1)),
                            SizedBox(width: land ? 14 : 2),
                          ],
                          _deckText(_speedText, () async {
                            const speeds = PlaybackSettings.speedOptions;
                            final idx = speeds.indexOf(_speed);
                            final next = speeds[(idx + 1) % speeds.length];
                            await _applySpeed(next);
                          }),
                          SizedBox(width: land ? 14 : 2),
                          if (widget.src == 'av' || widget.episodes.isNotEmpty)
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                setState(() {
                                  _subtitlesOn = !_subtitlesOn;
                                  _cueText = _subtitlesOn
                                      ? subtitleTextAt(_cues, _controller.value.position.inMilliseconds / 1000.0)
                                      : null;
                                });
                                _scheduleHide();
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                child: Icon(
                                  Icons.closed_caption_rounded,
                                  color: _subtitlesOn ? Colors.white : Colors.white38,
                                  size: 20,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 字幕（字号/描边/背景 跟随播放设置）
            if (_subtitlesOn && (_cueText ?? '').isNotEmpty)
              Positioned(
                left: 16 + pad.left,
                right: 16 + pad.right,
                bottom: land ? 26 : 148,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: PlaybackSettings.subBg ? const Color(0xB3000000) : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _cueText ?? '',
                        textAlign: TextAlign.center,
                        style: _cueStyle(),
                      ),
                    ),
                  ),
                ),
              ),
            // 手势/操作轻提示浮层（快进秒数 / 2x / 返回）
            if (_hud != null)
              Positioned(
                top: pad.top + (land ? 54 : 86),
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      decoration: BoxDecoration(
                        color: const Color(0xCC101219),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0x26FFFFFF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_hudIcon != null) ...[
                            Icon(_hudIcon, color: Colors.white, size: 16),
                            const SizedBox(width: 7),
                          ],
                          Text(
                            _hud ?? '',
                            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            // 播放菜单（右上收起式面板）：解码 / 倍速 / 字幕样式 / 音轨 / 连播
            if (_menuOpen && !_locked) _buildPlayerMenu(pad, land),
            // 选集抽屉遮罩（仅多集）
            if (_epDrawerOpen && widget.episodes.length > 1)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _epDrawerOpen = false),
                  child: const ColoredBox(color: Color(0x22000000)),
                ),
              ),
            // 选集抽屉：设计稿 drawer 单列 222pt（仅多集）
            if (_epDrawerOpen && widget.episodes.length > 1)
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                width: 222,
                child: GlassContainer(
                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(22)),
                  blur: 22,
                  color: const Color(0xE6101218),
                  child: SafeArea(
                    left: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 6, 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '选集 · 第 $_curEp 集',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                                ),
                              ),
                              InkWell(
                                customBorder: const CircleBorder(),
                                onTap: () => setState(() => _epDrawerOpen = false),
                                child: const SizedBox(
                                  width: 34,
                                  height: 34,
                                  child: Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (widget.episodes.length > 24)
                          SizedBox(
                            height: 28,
                            child: Row(
                              children: [
                                for (var idx = 0; idx < (widget.episodes.length / 24).ceil(); idx++) ...[
                                  Expanded(
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => setState(() => _epRange = idx),
                                      child: Container(
                                        margin: const EdgeInsets.symmetric(horizontal: 1),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: idx == _epRange ? AppColors.accent.withValues(alpha: .22) : Colors.transparent,
                                          borderRadius: BorderRadius.circular(13),
                                        ),
                                        child: Text(
                                          '${idx * 24 + 1}–${((idx + 1) * 24).clamp(1, widget.episodes.length)}',
                                          style: TextStyle(
                                            color: idx == _epRange ? AppColors.accent : Colors.white60,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: 4),
                        Expanded(
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                            itemCount: ((widget.episodes.length - _epRange * 24).clamp(0, 24)),
                            itemBuilder: (_, j) {
                              final i = _epRange * 24 + j;
                              final ep = widget.episodes[i];
                              final epNo = _epNoAt(i);
                              final active = epNo == _curEp;
                              final dl = widget.doneEps.contains(epNo);
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _switchEpisode(ep),
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 3),
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: active ? AppColors.accent.withValues(alpha: .18) : Colors.transparent,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Row(
                                    children: [
                                      _epArt(epNo, dl),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '第 $epNo 集',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: active ? AppColors.accent : Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              active ? (dl ? '正在播放 · 已下载' : '正在播放') : (dl ? '已下载' : '在线'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: active ? AppColors.accent : Colors.white54,
                                                fontSize: 10,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_locked)
              const Positioned(
                bottom: 86,
                left: 0,
                right: 0,
                child: Center(
                  child: Text('已锁定 · 解锁后可使用关闭手势', style: TextStyle(color: Colors.white54, fontSize: 10)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 蒙眼态占位：模糊封面 + 明确提示（不再整块黑屏），避免声音继续播放。
  Widget _privacyCover() {
    final cover = _coverForEpisode(_episodeAt(_curEp));
    return Stack(
      key: const ValueKey('player-privacy-cover'),
      fit: StackFit.expand,
      children: [
        _coverBackdrop(cover, tint: const Color(0x99050707)),
        const ColoredBox(color: Color(0x73000000)),
        const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.visibility_off_outlined, color: Colors.white70, size: 34),
              SizedBox(height: 10),
              Text('已开启隐私蒙眼',
                  style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
              SizedBox(height: 4),
              Text('播放已暂停，关闭蒙眼后继续',
                  style: TextStyle(color: Colors.white54, fontSize: 11)),
            ],
          ),
        ),
      ],
    );
  }

  /// v5.9: 切集局部提示里的目标集封面小缩略图（无封面退回深色底）。
  Widget _epCoverThumb(String cover) {
    final u = cover.trim().isEmpty ? '' : MediaHubApi.coverUrl(widget.src, {'cover': cover.trim(), 'id': widget.id});
    if (u.isEmpty) return const ColoredBox(color: Color(0xFF1B2530));
    return Image.network(
      u,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF1B2530)),
    );
  }

  /// 加载/缓冲态封面兜底：模糊封面 + 半透明遮罩；无封面时退回深色底。
  Widget _coverBackdrop(String cover, {required Color tint}) {
    final u = cover.trim().isEmpty ? '' : MediaHubApi.coverUrl(widget.src, {'cover': cover.trim(), 'id': widget.id});
    if (u.isEmpty) {
      return ColoredBox(color: tint);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Image.network(
            u,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF08090D)),
          ),
        ),
        ColoredBox(color: tint),
      ],
    );
  }

  Widget _loadingSkeleton({bool resolving = false}) {
    final cover = _coverForEpisode(_episodeAt(_curEp));
    return Stack(
      key: const ValueKey('player-resolving'),
      fit: StackFit.expand,
      children: [
        _coverBackdrop(cover, tint: const Color(0x99050707)),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(radius: 14, color: Colors.white70),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  _displayTitle.isEmpty ? '正在加载' : _displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 6),
              // v5.1: 两态分离 —— 只有等 playInfo 请求时才显示「正在解析播放线路…」；
              // URL 已有、只是创建控制器/加载首片时显示「正在加载视频…」。
              Text(resolving ? '正在解析播放线路…' : '正在加载视频…',
                  key: ValueKey(resolving ? 'player-loading-resolve' : 'player-loading-video'),
                  style: const TextStyle(color: Colors.white38, fontSize: 11)),
            ],
          ),
        ),
      ],
    );
  }

  TextStyle _cueStyle() {
    const stroke = [
      Shadow(offset: Offset(-1, -1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(1, -1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(-1, 1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(1, 1), blurRadius: 2, color: Colors.black),
      Shadow(offset: Offset(0, 2), blurRadius: 3, color: Colors.black),
    ];
    return TextStyle(
      color: Colors.white,
      fontSize: PlaybackSettings.subtitleFontSize,
      height: 1.35,
      fontWeight: FontWeight.w600,
      shadows: PlaybackSettings.subStroke ? stroke : null,
    );
  }

  Widget _menuTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
        child: Text(t, style: const TextStyle(color: Colors.white54, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: .4)),
      );

  Widget _menuChip(String label, bool on, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        constraints: const BoxConstraints(minHeight: 30),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: on ? AppColors.accent.withValues(alpha: .24) : const Color(0x1FFFFFFF),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: on ? AppColors.accent : const Color(0x22FFFFFF)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: on ? AppColors.accent : Colors.white,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _menuSwitchRow(String label, bool value, ValueChanged<bool> onChanged, {Key? key}) {
    return Row(
      children: [
        Expanded(child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500))),
        Transform.scale(
          scale: .74,
          child: Switch(
            key: key,
            value: value,
            activeColor: AppColors.accent,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  /// 右上角播放设置面板（不占主控制条：解码 / 倍速 / 字幕 / 音轨 / 连播）。
  Widget _buildPlayerMenu(EdgeInsets pad, bool land) {
    final tracks = _controller.audioTracks;
    final activeId = _controller.activeAudioTrackId;
    final selectedSubSize = PlaybackSettings.subSize;
    return Positioned(
      top: pad.top + (land ? 8 : 10) + 46,
      right: pad.right + (land ? 22 : 12),
      width: land ? 300 : 258,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * .8),
        child: GlassContainer(
          borderRadius: BorderRadius.circular(18),
          blur: 22,
          color: const Color(0xE6101218),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('播放设置', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                    ),
                    InkWell(
                      key: const ValueKey('player-menu-close'),
                      onTap: () => setState(() => _menuOpen = false),
                      customBorder: const CircleBorder(),
                      child: const SizedBox(
                        width: 30,
                        height: 30,
                        child: Icon(Icons.close_rounded, color: Colors.white70, size: 17),
                      ),
                    ),
                  ],
                ),
                _menuTitle('解码方式'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final d in PlaybackSettings.decodeOptions)
                      _menuChip(
                        PlaybackSettings.decodeLabel(d),
                        _decodePref == d,
                        () => _applyDecode(d),
                        key: ValueKey('decode-$d'),
                      ),
                  ],
                ),
                _menuTitle('倍速'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in PlaybackSettings.speedOptions)
                      _menuChip(
                        s == s.truncateToDouble() ? '${s.toInt()}×' : '$s×',
                        _speed == s,
                        () => _applySpeed(s),
                        key: ValueKey('speed-$s'),
                      ),
                  ],
                ),
                _menuTitle('字幕'),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < PlaybackSettings.subSizeLabels.length; i++)
                      _menuChip(
                        PlaybackSettings.subSizeLabels[i],
                        selectedSubSize == i,
                        () {
                          setState(() => PlaybackSettings.subSize = i);
                          PlaybackSettings.setSubSize(i);
                        },
                        key: ValueKey('subsize-$i'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                _menuSwitchRow(
                  '字幕描边',
                  PlaybackSettings.subStroke,
                  (v) {
                    setState(() => PlaybackSettings.subStroke = v);
                    PlaybackSettings.setSubStroke(v);
                  },
                  key: const ValueKey('sub-stroke'),
                ),
                _menuSwitchRow(
                  '字幕背景',
                  PlaybackSettings.subBg,
                  (v) {
                    setState(() => PlaybackSettings.subBg = v);
                    PlaybackSettings.setSubBg(v);
                  },
                  key: const ValueKey('sub-bg'),
                ),
                _menuSwitchRow(
                  '播完自动连播下一集',
                  _autoNext,
                  (v) {
                    setState(() => _autoNext = v);
                    PlaybackSettings.setAutoNext(v);
                  },
                  key: const ValueKey('auto-next'),
                ),
                if (tracks.length > 1) ...[
                  _menuTitle('音轨'),
                  for (final t in tracks)
                    InkWell(
                      key: ValueKey('audio-track-${t.id}'),
                      onTap: () => _selectAudioTrack(t),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                        decoration: BoxDecoration(
                          color: activeId == t.id ? AppColors.accent.withValues(alpha: .2) : const Color(0x14FFFFFF),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(activeId == t.id ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                                color: activeId == t.id ? AppColors.accent : Colors.white54, size: 14),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                t.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: activeId == t.id ? AppColors.accent : Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const TextStyle _timeStyle = TextStyle(
    color: Colors.white70,
    fontSize: 11,
  );

  Widget _topRound(IconData icon, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0x55151726),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x22FFFFFF)),
        ),
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }

  Widget _softPillAction(String text, VoidCallback onTap, {Key? key}) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: _softPill(text),
    );
  }

  Widget _iconGlass(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0x55151726),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x22FFFFFF)),
        ),
        child: Icon(icon, color: Colors.white, size: 18),
      ),
    );
  }

  Widget _softPill(String text) {
    return Container(
      constraints: const BoxConstraints(minHeight: 30),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0x801B1D29),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x2BFFFFFF)),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600, height: 1.15),
      ),
    );
  }

  Widget _deckText(String text, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 32),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Text(
          text,
          style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600, height: 1.1),
        ),
      ),
    );
  }

  Widget _transportPlay() {
    return InkWell(
      onTap: () async {
        if (Privacy.enabled.value) {
          _toast('已开启隐私蒙眼，关闭后才能播放');
          return;
        }
        if (_playing) {
          await _controller.pause();
          _awaitingStartHide = false;
          _hideTimer?.cancel();
          // v4.9: 暂停才显示播放按钮/遮罩
          if (mounted) {
            setState(() {
              _showOverlay = true;
              _playing = false;
            });
          }
          _syncProgressTicker();
        } else {
          _awaitingStartHide = true;
          _lastPos = _controller.value.position;
          await _playRespectingPrivacy(_controller);
          _hideTimer?.cancel();
          _syncProgressTicker();
        }
      },
      customBorder: const CircleBorder(),
      child: Container(
        width: 54,
        height: 54,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0x64151622),
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x2BFFFFFF)),
          boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 12)],
        ),
        child: Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 32),
      ),
    );
  }

  Widget _stepButton(IconData icon, String label, VoidCallback onTap, bool land) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0x64151622),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x2BFFFFFF)),
            ),
            child: Icon(icon, color: Colors.white, size: 28),
          ),
          if (land) ...[
            const SizedBox(height: 5),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500)),
          ],
        ],
      ),
    );
  }

  Widget _epArt(int epNo, bool dl) {
    final hasThumb = dl && widget.src.isNotEmpty && widget.id.isNotEmpty && widget.title.isNotEmpty;
    return ClipRRect(
      borderRadius: BorderRadius.circular(7),
      child: SizedBox(
        width: 68,
        height: 38,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (hasThumb)
              Image.network(
                MediaHubApi.epThumbUrl(widget.src, widget.id, epNo, widget.title),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => _epNumBox(epNo),
              )
            else
              _epNumBox(epNo),
            if (dl)
              Positioned(
                right: 3,
                top: 3,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(color: const Color(0xCC145C48), borderRadius: BorderRadius.circular(999)),
                  child: const Text('本地', style: TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w700, height: 1.1)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _epNumBox(int epNo) {
    return Container(
      alignment: Alignment.center,
      color: const Color(0x261B1D29),
      child: Text('$epNo', style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
