import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/mediahub_api.dart';
import '../data/sources.dart';
import '../models/models.dart';
import '../player/local_hls_proxy.dart';
import '../player/mh_video.dart';
import '../services/playback_resume.dart';
import '../services/playback_settings.dart';
import '../services/reason_text.dart';
import '../services/route_prefs.dart';
import '../state/privacy.dart';
import '../theme/tokens.dart';
import '../widgets/confirm_unlike.dart';
import '../widgets/media_card.dart';
import '../widgets/privacy_eye.dart';
import '../widgets/route_image.dart';
import '../screens/detail_page.dart';
import '../screens/player_page.dart';

String _feedPlayErrorText(Object e) {
  if (e is PlayResolveException) {
    return e.notice.isNotEmpty ? e.notice : playReasonNotice(e.reason);
  }
  if (e is TimeoutException) return reasonNotice('timeout');
  return '播放失败';
}

/// 推荐流共享视图（全站 + 单源复用）：纵向 PageView、起播/预取/预加载、
/// 进度条/时间、轻点暂停、双击喜欢、长按 2x、左右滑进详情、图集不可播提示。
class FeedView extends StatefulWidget {
  final List<MediaItem> items;
  final int initialIndex;
  /// 当前是否可见（IndexedStack 其它 tab 保活时需显式暂停）。
  final bool active;
  /// 列表项缺 src 时的兜底源 key。
  final String fallbackSrc;
  /// 滑到列表末尾附近时通知外层续拉下一页。
  final VoidCallback? onLoadMore;
  /// 当前条目变化（用于按 源+tab 记忆 index）。
  final ValueChanged<int>? onIndexChanged;
  /// 打开详情（返回 Future）；为空时按 item 的源自动找 SourceDef 进 DetailPage。
  final Future<void> Function(MediaItem item)? onOpenDetail;
  /// 底部悬浮控件（单源玻璃底栏）占用高度：底部信息/进度条上移避免被遮挡。
  final double bottomInset;

  /// 测试注入：替换真实解码控制器。
  static MhVideoController Function(String url, Map<String, String> headers)? debugControllerFactory;

  /// 测试注入：替换控制器 initialize 过程（验证切集局部 loading / 失败回退）。
  static Future<void> Function(MhVideoController ctrl)? debugInitializeHook;

  /// 测试观测：进度 ≥90% 触发的下一集预加载次数（v5.12）。
  static int debugNearEndPreloads = 0;

  /// 测试观测：播完自动切下一集次数（v5.12）。
  static int debugAutoNextSwitches = 0;

  /// 同一会话按内容记住当前集号（切走再回/详情返回保持当前集）。
  static final Map<String, int> _sessionEp = {};
  static void clearEpisodeMemoryForTest() => _sessionEp.clear();

  /// v5.9: 就绪播放时，视频按原始比例 contain 完整展示；留白用封面高斯虚化填充。
  /// 虚化幅度适中（12）——能看出封面轮廓但不抢视频主体，叠加暗遮罩保文字可读。
  static const double bgBlurSigma = 12;

  /// v5.9: 未就绪/首次加载仍全屏 cover 封面，仅做极轻虚化（2），保持封面清晰。
  static const double idleCoverBlurSigma = 2;

  /// 测试观测：当前存活/历史峰值的「下一条预加载」控制器数（同一时刻最多 1）。
  static int debugPreloadAlive = 0;
  static int debugPreloadPeak = 0;

  const FeedView({
    super.key,
    required this.items,
    this.initialIndex = 0,
    this.active = true,
    this.fallbackSrc = '',
    this.onLoadMore,
    this.onIndexChanged,
    this.onOpenDetail,
    this.bottomInset = 0,
  });

  @override
  State<FeedView> createState() => _FeedViewState();
}

class _FeedViewState extends State<FeedView> with WidgetsBindingObserver {
  final Map<int, MhVideoController> _controllers = {};
  final Set<int> _loading = {};
  final Set<int> _liked = {};
  bool _muted = true;
  final Map<int, String> _routeTag = {};
  final Map<int, String?> _notice = {};
  final Map<int, _Prepared> _prepared = {};
  final Map<int, Future<_Prepared?>> _prepFutures = {};
  final Map<int, _Prepared> _preparedProxy = {};
  final Map<int, Future<_Prepared?>> _prepFuturesProxy = {};
  final Set<int> _preferProxy = {};
  final Map<int, bool> _controllerProxy = {};
  final Set<int> _retrying = {};
  final Map<int, int> _retryCount = {};
  /// 图集/不可播条目：不解析 playInfo、不建控制器，只展示提示并可进详情。
  final Set<int> _nonPlayable = {};
  final Map<int, String> _nonPlayableHint = {};
  // ---- v5.12 多集：完整 eps 列表 / 当前集号 / 切换中状态 ----
  final Map<int, List<Episode>> _eps = {};
  final Map<int, int> _curEp = {};
  final Map<int, String> _lineId = {};
  final Map<int, int> _switchingEp = {};
  final Set<String> _nearEndPrefetched = {};
  final Set<String> _endedHandled = {};
  int _prefetchGen = 0;
  // ---- v4.6 下一条真预加载：同一时刻只保留 1 个已初始化的静音控制器 ----
  int? _preloadIndex;
  MhVideoController? _preloadController;
  bool _preloadProxy = false;
  Future<void>? _preloadInit;
  int _preloadGen = 0;
  bool _wasPlayingBeforePrivacy = false;
  bool _wasPlayingBeforeHide = false;
  final Map<int, Timer> _noticeTimers = {};
  late final PageController _pageController;
  late int _index;

  List<MediaItem> get _items => widget.items;

  String _srcOf(MediaItem it) => it.src.isNotEmpty ? it.src : widget.fallbackSrc;

  String _itemKey(int i) {
    final it = _items[i];
    return '${_srcOf(it)}/${it.id}';
  }

  int _epNoAt(List<Episode> eps, int index) {
    final e = eps[index];
    return e.ep > 0 ? e.ep : index + 1;
  }

  bool _hasMultipleEps(int i) => (_eps[i]?.length ?? 0) > 1;

  int _curEpOf(int i) => _curEp[i] ?? 1;

  int _epIndexOf(int i, int ep) {
    final eps = _eps[i];
    if (eps == null) return -1;
    for (var k = 0; k < eps.length; k++) {
      if (_epNoAt(eps, k) == ep) return k;
    }
    return -1;
  }

  @override
  void initState() {
    super.initState();
    // v5.13: 静音全局持久化——初始化读上次状态，并监听其它页面（PlayerPage）的切换。
    _muted = PlaybackSettings.muted;
    PlaybackSettings.mutedNotifier.addListener(_onGlobalMuteChanged);
    _index = widget.initialIndex.clamp(0, widget.items.isEmpty ? 0 : widget.items.length - 1);
    _pageController = PageController(initialPage: _index);
    Privacy.enabled.addListener(_onPrivacyChanged);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _items.isEmpty) return;
      _ensure(_index, play: widget.active);
      _prefetchAround(_index);
      if (widget.active) _preloadNext(_index);
    });
  }

  @override
  void didUpdateWidget(covariant FeedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _resumeForVisible();
      } else {
        _pauseForHidden();
      }
    }
    final grew = oldWidget.items.length != widget.items.length;
    if (grew && widget.items.isNotEmpty && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _items.isEmpty) return;
        if (_index >= _items.length) {
          _index = _items.length - 1;
        }
        if (_controllers[_index] == null && !_loading.contains(_index) && !_nonPlayable.contains(_index)) {
          _ensure(_index, play: widget.active);
        }
        _prefetchAround(_index);
        if (widget.active) _preloadNext(_index);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumeForVisible();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _pauseForHidden();
    }
  }

  /// 离开推荐流（进详情/全屏/切 tab/进后台）：暂停全部播放，释放预加载控制器。
  void _pauseForHidden() {
    final cur = _controllers[_index];
    _wasPlayingBeforeHide = cur?.value.isPlaying ?? false;
    for (final c in _controllers.values) {
      if (c.value.isPlaying) c.pause();
    }
    _releasePreload();
    if (mounted) setState(() {});
  }

  /// 回到前台且仍可见：恢复原先播放状态。
  void _resumeForVisible() {
    if (!mounted || !widget.active) return;
    if (Privacy.enabled.value) return;
    final cur = _controllers[_index];
    if (_wasPlayingBeforeHide && cur != null && cur.value.isInitialized && !cur.value.hasError) {
      cur.play();
    }
    _wasPlayingBeforeHide = false;
    _preloadNext(_index);
    if (mounted) setState(() {});
  }

  void _onGlobalMuteChanged() {
    if (!mounted) return;
    final v = PlaybackSettings.muted;
    _muted = v;
    for (final c in _controllers.values) {
      unawaited(c.setMuted(v).catchError((_) {}));
    }
    final pre = _preloadController;
    if (pre != null) unawaited(pre.setMuted(v).catchError((_) {}));
    setState(() {});
  }

  void _onPrivacyChanged() {
    if (!mounted) return;
    if (Privacy.enabled.value) {
      final cur = _controllers[_index];
      _wasPlayingBeforePrivacy = cur?.value.isPlaying ?? false;
      for (final c in _controllers.values) {
        if (c.value.isPlaying) c.pause();
      }
      _releasePreload();
      if (mounted) setState(() {});
    } else {
      final cur = _controllers[_index];
      if (_wasPlayingBeforePrivacy && cur != null && cur.value.isInitialized && !cur.value.hasError) {
        cur.play();
      }
      _wasPlayingBeforePrivacy = false;
      _preloadNext(_index);
      if (mounted) setState(() {});
    }
  }

  Future<_Prepared?> _prepare(int i, {bool? forceProxy, bool forceDirect = false}) {
    if (i < 0 || i >= _items.length) return Future.value(null);
    if (_nonPlayable.contains(i)) return Future.value(null);
    final fp = forceProxy ?? _preferProxy.contains(i);
    final cache = fp ? _preparedProxy : _prepared;
    final pendingMap = fp ? _prepFuturesProxy : _prepFutures;
    final hit = cache[i];
    if (hit != null) return Future.value(hit);
    final pending = pendingMap[i];
    if (pending != null) return pending;
    final fut = _doPrepare(i, fp, forceDirect);
    pendingMap[i] = fut;
    fut.whenComplete(() {
      if (pendingMap[i] == fut) pendingMap.remove(i);
    }).ignore();
    return fut;
  }

  Future<_Prepared?> _doPrepare(int i, bool forceProxy, bool forceDirect) async {
    final it = _items[i];
    final src = _srcOf(it);
    try {
      final preHint = galleryItemHint(it);
      if (preHint != null) {
        _markNonPlayable(i, preHint);
        return null;
      }
      final d = await MediaHubApi.instance.detail(src, it.id);
      final detailHint = unplayableDetailHint(d);
      if (detailHint != null) {
        _markNonPlayable(i, detailHint);
        return null;
      }
      final vid = d.id.isNotEmpty ? d.id : it.id;
      final lineId = d.lines.isNotEmpty ? '${d.lines.first['id'] ?? ''}' : '';
      final eps = d.eps;
      if (eps.isNotEmpty) {
        _eps[i] = eps;
        _lineId[i] = lineId;
      }
      final itemKey = _itemKey(i);
      int epNo = 1;
      if (eps.isNotEmpty) {
        final remembered = FeedView._sessionEp[itemKey];
        final cur = _curEp[i];
        bool hasEp(int e) {
          for (var k = 0; k < eps.length; k++) {
            if (_epNoAt(eps, k) == e) return true;
          }
          return false;
        }
        if (remembered != null && hasEp(remembered)) {
          epNo = remembered;
        } else if (cur != null && hasEp(cur)) {
          epNo = cur;
        } else {
          epNo = eps.first.ep > 0 ? eps.first.ep : 1;
        }
      }
      Episode? ep;
      if (eps.isNotEmpty) {
        for (var k = 0; k < eps.length; k++) {
          if (_epNoAt(eps, k) == epNo) {
            ep = eps[k];
            break;
          }
        }
      }
      final lineIdNow = lineId.isNotEmpty ? lineId : (_lineId[i] ?? '');
      final epidRaw = ep != null ? ep.playEpid(lineId: lineIdNow, pageId: vid) : lineIdNow;
      final String? epid = epidRaw.isEmpty ? null : epidRaw;
      final direct = ep?.directUrl.trim() ?? '';
      final PlayInfo info;
      if (direct.startsWith('http://') || direct.startsWith('https://')) {
        info = PlayInfo(direct, const {}, 'direct');
      } else {
        info = await MediaHubApi.instance.playInfo(src, vid,
            ep: epNo,
            epid: epid,
            forceProxy: forceProxy,
            forceDirect: forceDirect);
      }
      _curEp[i] = epNo;
      FeedView._sessionEp[itemKey] = epNo;
      final p = _Prepared(it: it, vid: vid, epNo: epNo, info: info, epid: epid);
      if (!mounted) return p;
      (forceProxy ? _preparedProxy : _prepared)[i] = p;
      final label = info.route == 'proxy' ? '代理' : (info.route == 'local' ? '本地' : 'CDN');
      setState(() => _routeTag[i] = label);
      _warmFirstSegment(info);
      return p;
    } catch (_) {
      return null;
    }
  }

  void _markNonPlayable(int i, String hint) {
    if (!mounted) return;
    setState(() {
      _nonPlayable.add(i);
      _nonPlayableHint[i] = hint;
      _notice.remove(i);
      _routeTag.remove(i);
    });
  }

  Future<void> _warmFirstSegment(PlayInfo info) async {
    if (Privacy.enabled.value) return;
    if (FeedView.debugControllerFactory != null) return;
    await LocalHlsProxy.instance.warm(info.url, info.headers);
  }

  void _preloadNext(int center) {
    if (!mounted) return;
    final target = center + 1;
    if (target < 0 || target >= _items.length || Privacy.enabled.value) {
      _releasePreload();
      return;
    }
    if (_preloadIndex == target && _preloadController != null) return;
    _releasePreload();
    final gen = _preloadGen;
    unawaited(_doPreloadNext(target, gen));
  }

  Future<void> _doPreloadNext(int target, int gen) async {
    try {
      final it = _items[target];
      final src = _srcOf(it);
      final manual = RoutePrefs.videoSync(src) ?? await RoutePrefs.manualVideo(src);
      if (!mounted || gen != _preloadGen) return;
      final forceProxy = _preferProxy.contains(target) || manual == 'proxy';
      final p = await _prepare(target, forceProxy: forceProxy, forceDirect: manual == 'direct');
      if (!mounted || gen != _preloadGen || p == null) return;
      final already = _controllers[target];
      if (already != null && already.value.isInitialized) return;
      final c = _newController(p.info.url, p.info.headers);
      _preloadController = c;
      _preloadIndex = target;
      _preloadProxy = p.info.route == 'proxy';
      FeedView.debugPreloadAlive++;
      if (FeedView.debugPreloadAlive > FeedView.debugPreloadPeak) {
        FeedView.debugPreloadPeak = FeedView.debugPreloadAlive;
      }
      final fut = () async {
        try {
          await c.setMuted(PlaybackSettings.muted);
          if (!c.value.isInitialized) await c.initialize();
        } catch (_) {}
      }();
      _preloadInit = fut;
      await fut;
      if (!mounted || !identical(_preloadController, c)) return;
      if (!c.value.isInitialized || c.value.hasError) {
        _releasePreload();
        return;
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<({MhVideoController ctrl, bool proxy})?> _takePreload(int i) async {
    if (_preloadIndex != i) return null;
    final c = _preloadController;
    final proxy = _preloadProxy;
    final pending = _preloadInit;
    _preloadController = null;
    _preloadIndex = null;
    _preloadInit = null;
    _preloadGen++;
    if (c == null) return null;
    if (FeedView.debugPreloadAlive > 0) FeedView.debugPreloadAlive--;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    if (!c.value.isInitialized || c.value.hasError) {
      try {
        await c.dispose();
      } catch (_) {}
      return null;
    }
    return (ctrl: c, proxy: proxy);
  }

  void _releasePreload() {
    _preloadGen++;
    final c = _preloadController;
    final pending = _preloadInit;
    _preloadController = null;
    _preloadIndex = null;
    _preloadInit = null;
    if (c == null) return;
    if (FeedView.debugPreloadAlive > 0) FeedView.debugPreloadAlive--;
    unawaited(() async {
      if (pending != null) {
        try {
          await pending;
        } catch (_) {}
      }
      try {
        await c.dispose();
      } catch (_) {}
    }());
  }

  void _prefetchAround(int center) {
    final gen = ++_prefetchGen;
    final order = <int>[center + 1, center + 2, center + 3, center - 1];
    Future<void> worker(int slot) async {
      for (var n = slot; n < order.length; n += 2) {
        if (!mounted || gen != _prefetchGen) return;
        final j = order[n];
        if ((j - _index).abs() > 3) continue;
        await _prepare(j);
      }
    }
    unawaited(Future.wait([worker(0), worker(1)]));
  }

  MhVideoController _newController(String url, Map<String, String> headers) {
    final f = FeedView.debugControllerFactory;
    if (f != null) return f(url, headers);
    return MhVideoController.networkUrl(Uri.parse(url), httpHeaders: headers);
  }

  Future<void> _ensureInitialized(MhVideoController c) async {
    if (c.value.isInitialized) return;
    final hook = FeedView.debugInitializeHook;
    if (hook != null) {
      await hook(c);
      return;
    }
    await c.initialize();
  }

  Future<({MhVideoController ctrl, bool proxy})> _initPlayback(
      MediaItem it, _Prepared p, {required bool initialProxy, required bool manualDirect}) async {
    final src = _srcOf(it);
    final direct = _newController(p.info.url, p.info.headers);
    if (initialProxy || manualDirect) {
      await _ensureInitialized(direct);
      return (ctrl: direct, proxy: initialProxy);
    }
    final winner = Completer<({MhVideoController ctrl, bool proxy})>();
    var failures = 0;
    var expected = 1;
    Object? lastErr;
    Timer? timer;

    void finish(({MhVideoController ctrl, bool proxy}) res) {
      if (!winner.isCompleted) {
        timer?.cancel();
        winner.complete(res);
      } else {
        unawaited(res.ctrl.dispose().catchError((_) {}));
      }
    }

    void fail(Object err, MhVideoController? ctrl) {
      lastErr = err;
      if (ctrl != null) unawaited(ctrl.dispose().catchError((_) {}));
      failures += 1;
      if (failures >= expected && !winner.isCompleted) {
        timer?.cancel();
        winner.completeError(lastErr!);
      }
    }

    unawaited(_ensureInitialized(direct).then((_) => finish((ctrl: direct, proxy: false))).catchError((e) => fail(e, direct)));

    timer = Timer(const Duration(milliseconds: 2500), () {
      if (winner.isCompleted || !mounted) return;
      expected += 1;
      unawaited(() async {
        MhVideoController? c;
        try {
          final pinfo = await MediaHubApi.instance.playInfo(src, p.vid, ep: p.epNo, epid: p.epid, forceProxy: true);
          if (winner.isCompleted) return;
          c = _newController(pinfo.url, pinfo.headers);
          await _ensureInitialized(c);
          finish((ctrl: c, proxy: true));
        } catch (e) {
          fail(e, c);
        }
      }());
    });

    return winner.future;
  }

  Future<void> _ensure(int i, {bool play = false}) async {
    if (i < 0 || i >= _items.length) return;
    if (_nonPlayable.contains(i)) return;
    if (_switchingEp.containsKey(i)) return;
    final src = _srcOf(_items[i]);
    var fp = _preferProxy.contains(i);
    final manual = RoutePrefs.videoSync(src) ?? await RoutePrefs.manualVideo(src);
    if (manual == 'proxy') fp = true;
    if (manual == 'direct') fp = false;
    final forceDirect = manual == 'direct';
    if (manual != null) {
      _prepared.remove(i);
      _preparedProxy.remove(i);
      _prepFutures.remove(i);
      _prepFuturesProxy.remove(i);
    }
    var c = _controllers[i];
    if (c != null && _controllerProxy[i] != fp) {
      _controllers.remove(i);
      _controllerProxy.remove(i);
      try { await c.dispose(); } catch (_) {}
      c = null;
    }
    if (c != null && (!c.value.isInitialized || c.value.hasError)) {
      _controllers.remove(i);
      _controllerProxy.remove(i);
      try { await c.dispose(); } catch (_) {}
      c = null;
      _prepared.remove(i);
      _preparedProxy.remove(i);
    }
    if (c == null) {
      if (_loading.contains(i)) return;
      _loading.add(i);
      MhVideoController? created;
      try {
        if (mounted) setState(() => _notice[i] = '解析播放线路中…');
        final it = _items[i];
        final itSrc = _srcOf(it);
        final p = await _prepare(i, forceProxy: fp, forceDirect: forceDirect);
        if (_nonPlayable.contains(i)) {
          if (mounted) setState(() => _notice.remove(i));
          return;
        }
        if (p == null) throw Exception('prepare failed');
        final info = p.info;
        final t0 = DateTime.now();
        var route = info.route;
        final pre = await _takePreload(i);
        try {
          if (pre != null && pre.ctrl.url == info.url) {
            created = pre.ctrl;
            route = pre.proxy ? 'proxy' : info.route;
            if (pre.proxy) _preferProxy.add(i);
            await created.setMuted(_muted);
            MediaHubApi.instance.reportRoute(itSrc, 'video', route, DateTime.now().difference(t0).inMilliseconds, true,
                extra: {'kernel': created.kernel, 'preloaded': 1});
          } else {
            if (pre != null) {
              try {
                await pre.ctrl.dispose();
              } catch (_) {}
            }
            final res = await _initPlayback(it, p, initialProxy: fp || info.route == 'proxy', manualDirect: forceDirect);
            created = res.ctrl;
            route = res.proxy ? 'proxy' : info.route;
            if (res.proxy) _preferProxy.add(i);
            await created.setMuted(_muted);
            MediaHubApi.instance.reportRoute(itSrc, 'video', route, DateTime.now().difference(t0).inMilliseconds, true,
                extra: {'kernel': created.kernel, 'open_ms': created.lastOpenMs, 'ready_ms': created.lastReadyMs});
          }
        } catch (_) {
          MediaHubApi.instance.reportRoute(itSrc, 'video', route, DateTime.now().difference(t0).inMilliseconds, false);
          if (info.route == 'proxy' || manual == 'proxy') rethrow;
          if (mounted) setState(() => _notice[i] = 'CDN 失败，切换代理线路…');
          final t1 = DateTime.now();
          final pinfo = await MediaHubApi.instance.playInfo(itSrc, p.vid, ep: p.epNo, forceProxy: true);
          final old = created;
          final next = _newController(pinfo.url, pinfo.headers);
          try {
            if (old != null) {
              await old.openUrl(pinfo.url, newHeaders: pinfo.headers);
              created = old;
            } else {
              await _ensureInitialized(next);
              created = next;
            }
          } catch (_) {
            try { await next.dispose(); } catch (_) {}
            final retry = _newController(pinfo.url, pinfo.headers);
            await _ensureInitialized(retry);
            created = retry;
          }
          final active0 = created;
          await active0.setMuted(_muted);
          MediaHubApi.instance.reportRoute(itSrc, 'video', 'proxy', DateTime.now().difference(t1).inMilliseconds, true,
              extra: {'kernel': active0.kernel, 'open_ms': active0.lastOpenMs, 'ready_ms': active0.lastReadyMs, 'fallback': 1});
          route = 'proxy';
          _preferProxy.add(i);
          created = active0;
        }
        final active = created;
        unawaited(active.setLooping(!_hasMultipleEps(i)));
        if (!mounted) {
          await active.dispose();
          return;
        }
        _retryCount[i] = 0;
        final label = route == 'proxy' ? '代理' : (route == 'local' ? '本地' : 'CDN');
        setState(() {
          _controllers[i] = active;
          _controllerProxy[i] = route == 'proxy';
          _routeTag[i] = label;
          _notice[i] = route == 'proxy' && info.route != 'proxy' ? '已回落代理线路' : null;
        });
        _attachController(i, active, p);
        _noticeTimers.remove(i)?.cancel();
        if (_notice[i] != null) {
          _noticeTimers[i] = Timer(const Duration(seconds: 4), () {
            if (mounted) setState(() => _notice.remove(i));
          });
        }
        c = active;
        try {
          final sec = await PlaybackResume.load(p.it.src, p.it.id, ep: p.epNo);
          if (sec > 3 && c.value.duration.inSeconds > sec + 2) {
            await c.seekTo(Duration(seconds: sec));
          }
        } catch (_) {}
      } catch (e) {
        try { await created?.dispose(); } catch (_) {}
        if (mounted) setState(() => _notice[i] = '${_feedPlayErrorText(e)} · 点击重试');
      } finally {
        _loading.remove(i);
      }
    }
    if (!mounted || c == null || !c.value.isInitialized) return;
    if (play && _index == i && widget.active && !Privacy.enabled.value) {
      await c.play();
      if (mounted) setState(() {});
    }
  }

  /// 绑定控制器监听：进度≥90%预取下一集、播完自动下一集、错误重试、按集保存进度。
  void _attachController(int i, MhVideoController active, _Prepared p) {
    active.addListener(() {
      if (!mounted || _controllers[i] != active) return;
      final v = active.value;
      if (v.hasError) {
        _scheduleRetry(i);
        return;
      }
      if (v.isInitialized && v.duration > Duration.zero) {
        _maybePrefetchNextEp(i, pos: v.position, dur: v.duration);
        _maybeAutoNextOnEnd(i, active, p.epNo);
      }
      if (v.isInitialized && v.position.inSeconds > 0 && v.position.inSeconds % 2 == 0) {
        PlaybackResume.save(p.it.src, p.it.id, v.position, ep: p.epNo);
      }
    });
  }

  /// 当前集剩余不足 10%（已播 ≥90%）时预取下一集播放信息；同一集只触发一次，
  /// 失败静默、不打断当前播放、最后一集不触发；切集后重置。
  void _maybePrefetchNextEp(int i, {required Duration pos, required Duration dur}) {
    if (!mounted) return;
    final eps = _eps[i];
    if (eps == null || eps.length <= 1) return;
    if (dur <= Duration.zero || pos <= Duration.zero) return;
    if (pos.inMilliseconds * 10 < dur.inMilliseconds * 9) return;
    if (_nonPlayable.contains(i) || _switchingEp.containsKey(i)) return;
    final curEp = _curEpOf(i);
    final idx = _epIndexOf(i, curEp);
    if (idx < 0 || idx + 1 >= eps.length) return;
    final nextEp = _epNoAt(eps, idx + 1);
    final itemKey = _itemKey(i);
    final key = '$itemKey:$curEp';
    if (_nearEndPrefetched.contains(key)) return;
    final src = _srcOf(_items[i]);
    if (src.isEmpty || src == 'av') return;
    final base = _prepared[i] ?? _preparedProxy[i];
    if (base != null && base.info.route == 'local') return;
    _nearEndPrefetched.add(key);
    FeedView.debugNearEndPreloads++;
    final next = eps[idx + 1];
    final nextDirect = next.directUrl.trim();
    if (nextDirect.startsWith('http://') || nextDirect.startsWith('https://')) return;
    final vid = base?.vid ?? _items[i].id;
    unawaited(() async {
      try {
        final lineId = _lineId[i] ?? '';
        final epid = next.playEpid(lineId: lineId, pageId: vid);
        await MediaHubApi.instance.playInfo(src, vid,
            ep: nextEp, epid: epid.isEmpty ? null : epid);
      } catch (_) {
        // 静默失败：不影响当前播放，切下一集仍可正常解析
      }
    }());
  }

  /// 播完检测（仅多集）：autoNext 开且有下一集自动切集；最后一集/关闭连播停在结尾不循环。
  void _maybeAutoNextOnEnd(int i, MhVideoController active, int epNo) {
    final eps = _eps[i];
    if (eps == null || eps.length <= 1) return; // 单集行为不变（循环）
    if (!widget.active) return;
    if (_switchingEp.containsKey(i)) return;
    final v = active.value;
    final ended = v.completed ||
        (v.duration.inMilliseconds > 3000 &&
            v.position.inMilliseconds >= v.duration.inMilliseconds - 400 &&
            !v.isPlaying);
    if (!ended) return;
    final key = '$i:$epNo';
    if (!_endedHandled.add(key)) return;
    if (!PlaybackSettings.autoNext) return; // 关闭连播：停在结尾
    final idx = _epIndexOf(i, epNo);
    if (idx < 0 || idx + 1 >= eps.length) return; // 最后一集不循环
    final nextEp = _epNoAt(eps, idx + 1);
    FeedView.debugAutoNextSwitches++;
    unawaited(_switchEpisode(i, nextEp, auto: true));
  }

  /// 为指定集解析播放信息（不污染当前 _prepared 缓存）。
  Future<_Prepared> _resolveEpisode(int i, int epNo) async {
    final it = _items[i];
    final src = _srcOf(it);
    String vid = it.id;
    final base = _prepared[i] ?? _preparedProxy[i];
    if (base != null) {
      vid = base.vid;
    } else {
      final d = await MediaHubApi.instance.detail(src, it.id);
      vid = d.id.isNotEmpty ? d.id : it.id;
      if (d.eps.isNotEmpty) _eps[i] = d.eps;
      if (d.lines.isNotEmpty) {
        final lid = '${d.lines.first['id'] ?? ''}';
        if (lid.isNotEmpty) _lineId[i] = lid;
      }
    }
    final eps = _eps[i] ?? const <Episode>[];
    Episode? ep;
    for (var k = 0; k < eps.length; k++) {
      if (_epNoAt(eps, k) == epNo) {
        ep = eps[k];
        break;
      }
    }
    final lineId = _lineId[i] ?? '';
    final epidRaw = ep != null ? ep.playEpid(lineId: lineId, pageId: vid) : lineId;
    final String? epid = epidRaw.isEmpty ? null : epidRaw;
    final direct = ep?.directUrl.trim() ?? '';
    final PlayInfo info;
    if (direct.startsWith('http://') || direct.startsWith('https://')) {
      info = PlayInfo(direct, const {}, 'direct');
    } else {
      info = await MediaHubApi.instance.playInfo(src, vid,
          ep: epNo,
          epid: epid,
          forceProxy: _preferProxy.contains(i));
    }
    return _Prepared(it: it, vid: vid, epNo: epNo, info: info, epid: epid);
  }

  /// 切集（v5.12）：新集就绪前旧集继续播放，仅局部 loading 提示；
  /// 成功后无损替换控制器；失败保留旧集并轻提示。
  Future<void> _switchEpisode(int i, int targetEp, {bool auto = false}) async {
    if (!mounted) return;
    if (i < 0 || i >= _items.length) return;
    if (_nonPlayable.contains(i)) return;
    final eps = _eps[i];
    if (eps == null || eps.isEmpty) return;
    if (_epIndexOf(i, targetEp) < 0) return;
    if (_switchingEp.containsKey(i)) return;
    final prevEp = _curEpOf(i);
    if (targetEp == prevEp) return;
    final old = _controllers[i];
    final itemKey = _itemKey(i);
    if (old != null && old.value.isInitialized) {
      try {
        await PlaybackResume.save(_srcOf(_items[i]), _items[i].id, old.value.position,
            ep: prevEp, force: true);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _switchingEp[i] = targetEp;
      _notice[i] = '正在加载第 $targetEp 集…';
    });
    _noticeTimers.remove(i)?.cancel();
    MhVideoController? created;
    try {
      final p = await _resolveEpisode(i, targetEp);
      if (!mounted) return;
      final nc = _newController(p.info.url, p.info.headers);
      created = nc;
      await _ensureInitialized(nc);
      if (!mounted) {
        await nc.dispose();
        return;
      }
      await nc.setMuted(_muted);
      unawaited(nc.setLooping(!_hasMultipleEps(i)));
      try {
        final sec = await PlaybackResume.load(p.it.src, p.it.id, ep: targetEp);
        if (sec > 3) await nc.seekTo(Duration(seconds: sec));
      } catch (_) {}
      if (!mounted) {
        await nc.dispose();
        return;
      }
      final playNow = _index == i && widget.active && !Privacy.enabled.value;
      // 新集已就绪：暂停旧集后替换，避免双音轨；旧集在此之前一直继续播放。
      if (old != null && old.value.isPlaying) {
        try {
          await old.pause();
        } catch (_) {}
      }
      if (_controllers[i] == old) _controllers.remove(i);
      _controllerProxy.remove(i);
      _prepared[i] = p;
      _preparedProxy.remove(i);
      _prepFutures.remove(i);
      _prepFuturesProxy.remove(i);
      _controllerProxy[i] = p.info.route == 'proxy';
      final label = p.info.route == 'proxy' ? '代理' : (p.info.route == 'local' ? '本地' : 'CDN');
      _routeTag[i] = label;
      _curEp[i] = targetEp;
      FeedView._sessionEp[itemKey] = targetEp;
      _nearEndPrefetched.removeWhere((k) => k.startsWith('$itemKey:'));
      _endedHandled.remove('$i:$targetEp');
      _notice[i] = null;
      _switchingEp.remove(i);
      _controllers[i] = nc;
      _attachController(i, nc, p);
      if (mounted) setState(() {});
      if (old != null) {
        unawaited(() async {
          try {
            await old.dispose();
          } catch (_) {}
        }());
      }
      if (playNow) {
        try {
          await nc.play();
        } catch (_) {}
        if (mounted) setState(() {});
      }
      if (auto) _preloadNext(i);
    } catch (_) {
      try {
        await created?.dispose();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _switchingEp.remove(i);
        _notice[i] = '第 $targetEp 集切换失败，保持第 $prevEp 集';
      });
      _noticeTimers.remove(i)?.cancel();
      _noticeTimers[i] = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _notice.remove(i));
      });
    }
  }

  /// 半屏选集列表（全屏内入口，不占底部控制条）。
  Future<void> _openEpisodeSheet(int i) async {
    if (!mounted) return;
    final eps = _eps[i] ?? const <Episode>[];
    if (eps.length <= 1) return;
    final curEp = _curEpOf(i);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final h = MediaQuery.of(ctx).size.height * 0.5;
        return Container(
          key: const ValueKey('feed-episode-sheet'),
          height: h,
          decoration: const BoxDecoration(
            color: Color(0xFF141B1F),
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    children: [
                      const Text('选集', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
                      const SizedBox(width: 8),
                      Text('第 $curEp 集 / 共 ${eps.length} 集',
                          key: const ValueKey('feed-episode-sheet-title'),
                          style: const TextStyle(color: Colors.white60, fontSize: 11)),
                      const Spacer(),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    key: const ValueKey('feed-episode-list'),
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    itemCount: eps.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, k) {
                      final no = _epNoAt(eps, k);
                      final on = no == curEp;
                      final downloaded = _items[i].downloaded;
                      return InkWell(
                        key: ValueKey('feed-episode-$no'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          if (no != _curEpOf(i)) unawaited(_switchEpisode(i, no));
                        },
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: on ? AppColors.brand.withValues(alpha: .18) : const Color(0x14FFFFFF),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: on ? AppColors.brand : const Color(0x1FFFFFFF)),
                          ),
                          child: Row(
                            children: [
                              Text('第 $no 集',
                                  style: TextStyle(
                                    color: on ? AppColors.brand : Colors.white,
                                    fontSize: 13,
                                    fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                                  )),
                              if (on) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(color: AppColors.brand, borderRadius: BorderRadius.circular(999)),
                                  child: const Text('当前', style: TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700)),
                                ),
                              ],
                              if (downloaded) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(color: const Color(0x22FFFFFF), borderRadius: BorderRadius.circular(999)),
                                  child: const Text('已下载', style: TextStyle(color: Colors.white70, fontSize: 9, fontWeight: FontWeight.w600)),
                                ),
                              ],
                              const Spacer(),
                              if (on) const Icon(Icons.check_circle_rounded, color: AppColors.brand, size: 18),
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
        );
      },
    );
  }

  void _onSeeked(int i, Duration pos) {
    final c = _controllers[i];
    if (c == null) return;
    _maybePrefetchNextEp(i, pos: pos, dur: c.value.duration);
  }

  void _scheduleRetry(int i) {
    if (_retrying.contains(i)) return;
    final n = _retryCount[i] ?? 0;
    if (n >= 3) {
      if (mounted) setState(() => _notice[i] = '播放失败 · 点击重试');
      return;
    }
    _retryCount[i] = n + 1;
    _retrying.add(i);
    Future<void>.delayed(Duration(milliseconds: 700 + n * 800), () async {
      if (!mounted) return;
      if (n >= 1) _preferProxy.add(i);
      final old = _controllers.remove(i);
      _controllerProxy.remove(i);
      _prepared.remove(i);
      try { await old?.dispose(); } catch (_) {}
      if (!mounted) return;
      setState(() {
        _routeTag.remove(i);
        _notice[i] = '播放中断，切换代理重试…';
      });
      await _ensure(i, play: true);
      _retrying.remove(i);
    });
  }

  Future<void> _switchRoute(int i) async {
    final src = i >= 0 && i < _items.length ? _srcOf(_items[i]) : '';
    final cur = src.isEmpty ? null : await RoutePrefs.manualVideo(src);
    final String? next = cur == null ? 'direct' : (cur == 'direct' ? 'proxy' : null);
    if (next == 'proxy') {
      _preferProxy.add(i);
    } else {
      _preferProxy.remove(i);
    }
    _prepared.remove(i);
    _preparedProxy.remove(i);
    final old = _controllers.remove(i);
    _controllerProxy.remove(i);
    try { await old?.dispose(); } catch (_) {}
    if (!mounted) return;
    await RoutePrefs.setManualVideo(src, next);
    if (!mounted) return;
    setState(() {
      _routeTag.remove(i);
      _notice[i] = next == null ? '切换到自动线路…' : (next == 'proxy' ? '切换到代理线路…' : '切换到 CDN 线路…');
    });
    await _ensure(i, play: true);
  }

  Future<void> _toggleMute(int i) async {
    final next = !PlaybackSettings.muted;
    await PlaybackSettings.setMuted(next);
    // notifier 会同步所有活跃/预加载控制器；此处兜底当前条目控制器。
    final c = _controllers[i];
    if (c != null) await c.setMuted(next);
  }

  Future<void> _toggleLike(int i, {bool onlyAdd = false}) async {
    if (i < 0 || i >= _items.length) return;
    final it = _items[i];
    final src = _srcOf(it);
    final was = _liked.contains(i);
    if (was && onlyAdd) return;
    if (was) {
      final ok = await confirmUnlike(context, title: it.title);
      if (!ok || !mounted) return;
    }
    setState(() {
      if (was) { _liked.remove(i); } else { _liked.add(i); }
    });
    try {
      await MediaHubApi.instance.tasteSet(
        src: src,
        vid: it.id,
        verdict: was ? '' : 'like',
        confirmed: was,
        title: it.title,
        cover: it.cover,
      );
    } catch (_) {
      if (mounted) setState(() {
        if (was) { _liked.add(i); } else { _liked.remove(i); }
      });
    }
  }

  void _savePosition(int i) {
    final c = _controllers[i];
    final p = _prepared[i] ?? _preparedProxy[i];
    if (c != null && p != null && c.value.isInitialized && c.value.position.inSeconds > 0) {
      PlaybackResume.save(p.it.src, p.it.id, c.value.position, ep: p.epNo, force: true);
    }
  }

  Future<void> _openFullscreen(int i) async {
    if (i < 0 || i >= _items.length) return;
    if (_nonPlayable.contains(i)) {
      _openDetail(_items[i]);
      return;
    }
    final it = _items[i];
    final src = _srcOf(it);
    final c = _controllers[i];
    final p = _prepared[i] ?? _preparedProxy[i];
    final url = p?.info.url ?? feedFallbackPlayUrl(src, it.id);
    final pos = (c != null && c.value.isInitialized) ? c.value.position : Duration.zero;
    _pauseAllExcept(-1);
    _wasPlayingBeforeHide = true;
    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PlayerPage(
          url: url,
          title: it.title,
          sourceName: sourceLabel(src),
          src: src,
          id: it.id,
          headers: p?.info.headers ?? const {},
          route: (_controllerProxy[i] ?? false) ? 'proxy' : 'direct',
          initialPosition: pos,
          initialEp: p?.epNo ?? _curEpOf(i),
          episodes: _eps[i] ?? const [],
          controller: (c != null && c.value.isInitialized) ? c : null,
        ),
      ),
    );
    if (!mounted) return;
    _resumeForVisible();
    setState(() {});
  }

  void _pauseAllExcept(int keep) {
    for (final e in _controllers.entries) {
      if (e.key != keep && e.value.value.isPlaying) e.value.pause();
    }
  }

  Future<void> _disposeFar(int around) async {
    final far = _controllers.keys.where((i) => (i - around).abs() > 1).toList();
    for (final i in far) {
      final c = _controllers.remove(i);
      _controllerProxy.remove(i);
      _prepared.remove(i);
      _preparedProxy.remove(i);
      _prepFutures.remove(i);
      _prepFuturesProxy.remove(i);
      try { await c?.dispose(); } catch (_) {}
    }
    _prepared.removeWhere((k, _) => (k - around).abs() > 6);
    _preparedProxy.removeWhere((k, _) => (k - around).abs() > 6);
    _prepFutures.removeWhere((k, _) => (k - around).abs() > 6);
    _prepFuturesProxy.removeWhere((k, _) => (k - around).abs() > 6);
  }

  void _onPageChanged(int i) {
    _savePosition(_index);
    _pauseAllExcept(i);
    setState(() => _index = i);
    widget.onIndexChanged?.call(i);
    _prefetchAround(i);
    unawaited(_ensure(i, play: true).whenComplete(() {
      if (mounted && _index == i) _preloadNext(i);
    }));
    unawaited(_disposeFar(i));
    if (i >= _items.length - 3) widget.onLoadMore?.call();
  }

  Future<void> _openDetail(MediaItem it) async {
    final srcKey = _srcOf(it);
    _controllers[_index]?.pause();
    _releasePreload();
    _wasPlayingBeforeHide = true;
    if (widget.onOpenDetail != null) {
      await widget.onOpenDetail!(it);
    } else {
      final src = findSource(srcKey) ??
          SourceDef(
            key: srcKey,
            name: it.sub.isNotEmpty ? it.sub.split(' · ').first : srcKey,
            group: '其他',
            desc: '',
            layout: 'poster',
            ratio: 'video',
            actions: const ['筛选', '收藏', '我的'],
            tabs: const [TabDef('new', '最新')],
          );
      await Navigator.of(context).push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: it)));
    }
    if (!mounted) return;
    _resumeForVisible();
    if (mounted) _ensure(_index, play: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Privacy.enabled.removeListener(_onPrivacyChanged);
    PlaybackSettings.mutedNotifier.removeListener(_onGlobalMuteChanged);
    _releasePreload();
    for (final i in _controllers.keys) {
      _savePosition(i);
    }
    for (final t in _noticeTimers.values) {
      t.cancel();
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) return const SizedBox.shrink();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppStatusBarStyle.light,
      child: PageView.builder(
        controller: _pageController,
        scrollDirection: Axis.vertical,
        itemCount: _items.length,
        onPageChanged: _onPageChanged,
        itemBuilder: (_, i) => ValueListenableBuilder<bool>(
          valueListenable: Privacy.enabled,
          builder: (_, priv, __) => _FeedSlide(
            item: _items[i],
            srcKey: _srcOf(_items[i]),
            index: i,
            total: _items.length,
            controller: _controllers[i],
            liked: _liked.contains(i),
            privacy: priv,
            routeTag: _routeTag[i],
            notice: _notice[i],
            nonPlayable: _nonPlayable.contains(i),
            nonPlayableHint: _nonPlayableHint[i],
            bottomInset: widget.bottomInset,
            episodes: _eps[i] ?? const <Episode>[],
            currentEp: _curEpOf(i),
            switchingEp: _switchingEp[i],
            onEpisodes: () => _openEpisodeSheet(i),
            onSeeked: (pos) => _onSeeked(i, pos),
            onTap: () async {
              if (_nonPlayable.contains(i)) {
                _openDetail(_items[i]);
                return;
              }
              final c = _controllers[i];
              if (c != null && c.value.isInitialized) {
                if (c.value.isPlaying) {
                  await c.pause();
                } else {
                  await c.play();
                }
                setState(() {});
              } else {
                _ensure(i, play: true);
              }
            },
            onDoubleTap: () => _toggleLike(i, onlyAdd: true),
            onLongPressStart: () => _controllers[i]?.setPlaybackSpeed(2.0),
            onLongPressEnd: () => _controllers[i]?.setPlaybackSpeed(1.0),
            onToggleLike: () => _toggleLike(i),
            onDetail: () => _openDetail(_items[i]),
            onFullscreen: () => _openFullscreen(i),
            onRetry: () => _ensure(i, play: true),
            onSwitchRoute: () => _switchRoute(i),
            muted: _muted,
            onToggleMute: () => _toggleMute(i),
          ),
        ),
      ),
    );
  }
}

class _FeedSlide extends StatefulWidget {
  final MediaItem item;
  final String srcKey;
  final int index;
  final int total;
  final MhVideoController? controller;
  final bool liked;
  final bool privacy;
  final String? routeTag;
  final String? notice;
  final bool nonPlayable;
  final String? nonPlayableHint;
  final double bottomInset;
  final List<Episode> episodes;
  final int currentEp;
  final int? switchingEp;
  final VoidCallback onEpisodes;
  final ValueChanged<Duration> onSeeked;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;
  final VoidCallback onToggleLike;
  final VoidCallback onDetail;
  final VoidCallback onFullscreen;
  final VoidCallback onRetry;
  final VoidCallback onSwitchRoute;
  final bool muted;
  final VoidCallback onToggleMute;

  const _FeedSlide({
    required this.item,
    required this.srcKey,
    required this.index,
    required this.total,
    required this.controller,
    required this.liked,
    this.privacy = false,
    this.routeTag,
    this.notice,
    this.nonPlayable = false,
    this.nonPlayableHint,
    this.bottomInset = 0,
    this.episodes = const [],
    this.currentEp = 1,
    this.switchingEp,
    required this.onEpisodes,
    required this.onSeeked,
    required this.onTap,
    required this.onDoubleTap,
    required this.onLongPressStart,
    required this.onLongPressEnd,
    required this.onToggleLike,
    required this.onDetail,
    required this.onFullscreen,
    required this.onRetry,
    required this.onSwitchRoute,
    this.muted = true,
    required this.onToggleMute,
  });

  @override
  State<_FeedSlide> createState() => _FeedSlideState();
}

class _FeedSlideState extends State<_FeedSlide> {
  double _hDrag = 0;

  @override
  Widget build(BuildContext context) {
    final img = MediaHubApi.coverUrl(widget.srcKey, widget.item);
    final c = widget.controller;
    final ready = c != null && c.value.isInitialized && !c.value.hasError;
    final playing = ready && c.value.isPlaying;
    final srcName = widget.item.sub.isNotEmpty ? widget.item.sub.split(' · ').first : sourceLabel(widget.srcKey);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTap: widget.onDoubleTap,
      onLongPressStart: (_) => widget.onLongPressStart(),
      onLongPressEnd: (_) => widget.onLongPressEnd(),
      onLongPressCancel: widget.onLongPressEnd,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (_) => _hDrag = 0,
      onHorizontalDragUpdate: (d) => _hDrag += d.delta.dx,
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        // v5.7: 仅左滑（速度/位移为负）进入详情；右滑不响应，避免与返回手势误触。
        if (FeedGestures.isDetailSwipe(v) || _hDrag <= -100) {
          widget.onDetail();
        }
        _hDrag = 0;
      },
      child: _visual(context, img, c, ready, playing, srcName, widget.privacy),
    );
  }

  Widget _visual(BuildContext context, String img, MhVideoController? c, bool ready, bool playing, String srcName, bool privacy) {
    final item = widget.item;
    final bottomInset = widget.bottomInset;
    return Stack(
      fit: StackFit.expand,
      children: [
        Container(color: const Color(0xFF0A1412)),
        if (privacy && img.isNotEmpty)
          PrivacyBlur(
            sigma: 10,
            child: RouteImage(src: widget.srcKey, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
          ),
        // v5.9: 视频就绪——封面做适度高斯虚化背景（无封面用深色底），视频 contain 居中不裁切。
        if (!privacy && ready)
          Positioned.fill(
            child: img.isNotEmpty
                ? ClipRect(
                    child: ImageFiltered(
                      key: const ValueKey('feed-video-bg'),
                      imageFilter: ui.ImageFilter.blur(sigmaX: FeedView.bgBlurSigma, sigmaY: FeedView.bgBlurSigma),
                      child: RouteImage(src: widget.srcKey, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
                    ),
                  )
                : const ColoredBox(color: Color(0xFF0A1412)),
          ),
        if (!privacy && ready)
          const Positioned.fill(
            child: IgnorePointer(child: ColoredBox(color: Color(0x66000000))),
          ),
        if (!privacy && ready)
          Center(
            child: FittedBox(
              key: const ValueKey('feed-video-contain'),
              fit: BoxFit.contain,
              clipBehavior: Clip.none,
              child: SizedBox(
                width: c!.value.size.width > 0 ? c.value.size.width : 1280,
                height: c.value.size.height > 0 ? c.value.size.height : 720,
                child: c.buildVideo(),
              ),
            ),
          )
        // v5.9: 未就绪/首次加载：全屏 cover 封面保持现状，仅极轻虚化（比播放态背景更清晰）。
        else if (!privacy && img.isNotEmpty)
          ClipRect(
            child: ImageFiltered(
              key: const ValueKey('feed-idle-bg'),
              imageFilter: ui.ImageFilter.blur(sigmaX: FeedView.idleCoverBlurSigma, sigmaY: FeedView.idleCoverBlurSigma),
              child: RouteImage(src: widget.srcKey, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
            ),
          ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, .35, .65, 1],
              colors: [Color(0x55000000), Color(0x00000000), Color(0x44000000), Color(0xDD000000)],
            ),
          ),
        ),
        if (widget.notice != null || widget.routeTag != null)
          Positioned(
            left: 14,
            top: MediaQuery.of(context).padding.top + 58,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.notice != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0x99000000),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: const Color(0x44FFFFFF)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.notice!.contains('中') || widget.notice!.contains('切换') || widget.notice!.contains('加载'))
                          const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.white70))
                        else
                          const Icon(Icons.info_outline_rounded, size: 12, color: Colors.white70),
                        const SizedBox(width: 6),
                        Text(widget.notice!, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                if (widget.routeTag != null && widget.notice == null)
                  GestureDetector(
                    onTap: widget.onSwitchRoute,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0x99000000),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: widget.routeTag == '代理' ? const Color(0x66FFD08A) : const Color(0x669FE3B4)),
                      ),
                      child: Text(
                        widget.routeTag == '代理' ? '代理' : (widget.routeTag == '本地' ? '本地' : 'CDN'),
                        style: TextStyle(color: widget.routeTag == '代理' ? const Color(0xFFFFD08A) : const Color(0xFF9FE3B4), fontSize: 10, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (!playing && !widget.nonPlayable)
          Center(
            child: InkWell(
              onTap: widget.onRetry,
              customBorder: const CircleBorder(),
              child: Container(
                width: 58,
                height: 58,
                decoration: const BoxDecoration(color: Color(0x77FFFFFF), shape: BoxShape.circle),
                child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34),
              ),
            ),
          ),
        if (widget.nonPlayable)
          Center(
            child: Container(
              key: const ValueKey('feed-nonplayable-hint'),
              margin: const EdgeInsets.symmetric(horizontal: 34),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xAA000000),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0x33FFFFFF)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.photo_library_outlined, color: Colors.white70, size: 28),
                  const SizedBox(height: 6),
                  Text(
                    widget.nonPlayableHint ?? '图集内容 · 点击查看详情',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        Positioned(
          right: 12,
          bottom: 118 + bottomInset,
          child: Column(
            children: [
              if (!widget.nonPlayable) ...[
                _sideAction(widget.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, widget.muted ? '静音' : '有声', Colors.white, onTap: widget.onToggleMute, showLabel: !playing),
                const SizedBox(height: 16),
              ],
              if (widget.episodes.length > 1) ...[
                _sideAction(Icons.playlist_play_rounded, '选集', Colors.white, key: const ValueKey('feed-episode-btn'), onTap: widget.onEpisodes, showLabel: !playing),
                const SizedBox(height: 16),
              ],
              _sideAction(Icons.favorite_rounded, widget.liked ? '已喜欢' : '喜欢', widget.liked ? AppColors.accent : Colors.white, onTap: widget.onToggleLike, showLabel: !playing),
              const SizedBox(height: 16),
              if (!widget.nonPlayable) ...[
                _sideAction(Icons.swap_horiz_rounded, '线路', Colors.white, onTap: widget.onSwitchRoute, showLabel: !playing),
                const SizedBox(height: 16),
                _sideAction(Icons.fullscreen_rounded, '全屏', Colors.white, onTap: widget.onFullscreen, key: const ValueKey('feed-fullscreen-btn'), showLabel: !playing),
                const SizedBox(height: 16),
              ],
              _sideAction(Icons.info_outline_rounded, '详情', Colors.white, onTap: widget.onDetail, showLabel: !playing),
            ],
          ),
        ),
        // 底部信息层：来源/序号/标题 + 进度条与时间（与详情页/播放器风格一致）
        Positioned(
          left: 0,
          right: 0,
          bottom: MediaQuery.of(context).padding.bottom + bottomInset,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 72, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        BadgePill(srcName),
                        const SizedBox(width: 6),
                        Text('${widget.index + 1} / ${widget.total}', style: const TextStyle(color: Colors.white60, fontSize: 10)),
                        if (widget.episodes.length > 1) ...[
                          const SizedBox(width: 8),
                          GestureDetector(
                            key: const ValueKey('feed-episode-entry'),
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.onEpisodes,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0x66000000),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: const Color(0x33FFFFFF)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '第 ${widget.currentEp} 集 / 共 ${widget.episodes.length} 集',
                                    style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600),
                                  ),
                                  if (widget.switchingEp != null) ...[
                                    const SizedBox(width: 5),
                                    const SizedBox(width: 9, height: 9, child: CircularProgressIndicator(strokeWidth: 1.4, color: Colors.white70)),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 8),
                    privacy
                        ? PrivacyBlur(sigma: 8, child: Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700, height: 1.35)))
                        : Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700, height: 1.35)),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              if (!privacy && ready)
                FeedBottomControls(
                  controller: c!,
                  onFullscreen: widget.onFullscreen,
                  onSeeked: widget.onSeeked,
                )
              else
                const SizedBox(height: 14),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sideAction(IconData icon, String label, Color color, {VoidCallback? onTap, Key? key, bool showLabel = true}) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: const BoxDecoration(color: Color(0x55000000), shape: BoxShape.circle),
            child: Icon(icon, color: color, size: 22),
          ),
          if (showLabel) ...[
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: Colors.white70, fontSize: 9, fontWeight: FontWeight.w500)),
          ],
        ],
      ),
    );
  }
}

class FeedBottomControls extends StatefulWidget {
  final MhVideoController controller;
  final VoidCallback onFullscreen;
  final ValueChanged<Duration>? onSeeked;
  const FeedBottomControls({super.key, required this.controller, required this.onFullscreen, this.onSeeked});

  @override
  State<FeedBottomControls> createState() => _FeedBottomControlsState();
}

class _FeedBottomControlsState extends State<FeedBottomControls> {
  bool _expanded = false;
  double? _dragRatio;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTick);
  }

  @override
  void didUpdateWidget(covariant FeedBottomControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTick);
      widget.controller.addListener(_onTick);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTick);
    super.dispose();
  }

  void _onTick() {
    if (mounted && _dragRatio == null) setState(() {});
  }

  String _fmt(Duration d) {
    final s = d.inSeconds;
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final r = (s % 60).toString().padLeft(2, '0');
    return '$m:$r';
  }

  @override
  Widget build(BuildContext context) {
    final val = widget.controller.value;
    final durMs = val.duration.inMilliseconds;
    final ratio = _dragRatio ?? (durMs > 0 ? (val.position.inMilliseconds / durMs).clamp(0.0, 1.0) : 0.0);

    if (!_expanded) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _expanded = true),
        onHorizontalDragUpdate: (d) {
          final box = context.findRenderObject() as RenderBox?;
          if (box == null || durMs <= 0) return;
          final local = box.globalToLocal(d.globalPosition);
          setState(() => _dragRatio = (local.dx / box.size.width).clamp(0.0, 1.0));
        },
        onHorizontalDragEnd: (_) {
          if (_dragRatio != null && durMs > 0) {
            final target = Duration(milliseconds: (_dragRatio! * durMs).round());
            widget.controller.seekTo(target);
            widget.onSeeked?.call(target);
          }
          setState(() => _dragRatio = null);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_dragRatio != null)
              Container(
                key: const ValueKey('feed-drag-hud'),
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: const Color(0xCC0C0F18), borderRadius: BorderRadius.circular(999)),
                child: Text(
                  '${_fmt(Duration(milliseconds: durMs > 0 ? (_dragRatio! * durMs).round() : 0))} / ${_fmt(val.duration)} · ${(ratio * 100).round()}%',
                  style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                ),
              ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              alignment: Alignment.center,
              child: Row(
                children: [
                  Text(_fmt(val.position), style: const TextStyle(color: Colors.white70, fontSize: 10)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        value: ratio,
                        minHeight: 3,
                        backgroundColor: Colors.white24,
                        valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFFA0C9FF)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(_fmt(val.duration), style: const TextStyle(color: Colors.white70, fontSize: 10)),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: const BoxDecoration(
        color: Color(0xCC0C0F18),
        border: Border(top: BorderSide(color: Color(0x22FFFFFF))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              GestureDetector(
                onTap: () => val.isPlaying ? widget.controller.pause() : widget.controller.play(),
                child: Icon(val.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 8),
              Text(
                _dragRatio == null
                    ? '${_fmt(val.position)} / ${_fmt(val.duration)}'
                    : '${_fmt(Duration(milliseconds: durMs > 0 ? (_dragRatio! * durMs).round() : 0))} / ${_fmt(val.duration)} · ${(ratio * 100).round()}%',
                key: const ValueKey('feed-time-label'),
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
              const Spacer(),
              GestureDetector(
                onTap: widget.onFullscreen,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: const Color(0x33A0C9FF), borderRadius: BorderRadius.circular(999)),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.fullscreen_rounded, color: Colors.white, size: 15),
                      SizedBox(width: 4),
                      Text('全屏', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => setState(() => _expanded = false),
                child: const Icon(Icons.close_rounded, color: Colors.white60, size: 18),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              activeTrackColor: const Color(0xFFA0C9FF),
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
            ),
            child: Slider(
              key: const ValueKey('feed-seek-slider'),
              value: ratio,
              onChanged: (v) => setState(() => _dragRatio = v),
              onChangeEnd: (v) {
                if (durMs > 0) {
                  final target = Duration(milliseconds: (v * durMs).round());
                  widget.controller.seekTo(target);
                  widget.onSeeked?.call(target);
                }
                setState(() => _dragRatio = null);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Prepared {
  final MediaItem it;
  final String vid;
  final int epNo;
  final PlayInfo info;
  final String? epid;
  const _Prepared({required this.it, required this.vid, required this.epNo, required this.info, this.epid});
}

/// 全屏回退地址：没有预解析结果时用裸 playUrl；走 m3u8 端点时显式 force_proxy=1。
String feedFallbackPlayUrl(String src, String id) {
  final url = MediaHubApi.playUrl(src, id);
  if (!url.contains('/api/s/m3u8')) return url;
  return '$url${url.contains('?') ? '&' : '?'}force_proxy=1';
}

/// 列表项本身标记图集/图文（非视频）时直接判定不可播。
String? galleryItemHint(MediaItem it) {
  final k = '${it.type} ${it.kind}'.toLowerCase();
  if (RegExp(r'gallery|album|photo|\bimage\b|图集').hasMatch(k)) {
    return '图集内容 · 点击查看详情';
  }
  return null;
}

/// 详情返回图集/不可播/被限制时，不解析 playInfo、不建控制器。
String? unplayableDetailHint(MediaDetail d) {
  final transient = d.fetching || d.transient || d.retryable;
  final permanent = d.offline || d.paidVideo || (!d.playable && !transient);
  if (!permanent) {
    if (!transient && d.eps.isEmpty && d.imgs.isNotEmpty) return '图集内容 · 点击查看详情';
    return null;
  }
  if (d.imgs.isNotEmpty && d.eps.isEmpty && !d.offline && !d.paid) return '图集内容 · 点击查看详情';
  final msg = d.notice.isNotEmpty ? d.notice : d.unplayableReason;
  if (msg.isNotEmpty) return '$msg · 点击查看详情';
  return d.blocked ? '内容暂不可播 · 点击查看详情' : '不可播放 · 点击查看详情';
}

/// 推荐流手势判定（v5.7）：仅左滑进入详情（速度为负），右滑不响应。
class FeedGestures {
  static const double swipeVelocity = 260;
  static bool isDetailSwipe(double velocity) => velocity < -swipeVelocity;
}
