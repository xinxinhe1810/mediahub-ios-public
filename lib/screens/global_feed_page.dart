import 'dart:async';
import 'package:flutter/cupertino.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../player/local_hls_proxy.dart';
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
import '../widgets/privacy_eye.dart';
import 'detail_page.dart';
import 'player_page.dart';

/// 全站推荐流（对齐 Web /feed）：纵向 PageView、分页、按源/主题混排。
class GlobalFeedPage extends StatefulWidget {
  final VoidCallback? onOpenSources;
  final VoidCallback? onSearch;
  /// 当前是否处于可见底栏 tab（IndexedStack 里其它 tab 会保活，需显式暂停）。
  final bool active;
  /// 预取窗：当前条之后预解析 playInfo 的条数（v4.3）。
  static const int prefetchWindow = 3;
  /// 测试注入：替换真实解码控制器（验证切 tab/后台暂停）。
  static MhVideoController Function(String url, Map<String, String> headers)? debugControllerFactory;
  /// 测试观测：当前存活/历史峰值的「下一条预加载」控制器数（同一时刻最多 1）。
  @visibleForTesting
  static int debugPreloadAlive = 0;
  @visibleForTesting
  static int debugPreloadPeak = 0;
  const GlobalFeedPage({super.key, this.onOpenSources, this.onSearch, this.active = true});

  @override
  State<GlobalFeedPage> createState() => _GlobalFeedPageState();
}

class _GlobalFeedPageState extends State<GlobalFeedPage> with WidgetsBindingObserver {
  final _items = <MediaItem>[];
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
  int _index = 0;
  int _page = 1;
  bool _initialLoading = true;
  bool _loadingMore = false;
  bool _end = false;
  bool _failed = false;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    Privacy.enabled.addListener(_onPrivacyChanged);
    WidgetsBinding.instance.addObserver(this);
    _load(reset: true);
  }

  @override
  void didUpdateWidget(covariant GlobalFeedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _resumeForVisible();
      } else {
        _pauseForHidden();
      }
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

  /// 回到前台且仍在推荐流 tab：恢复原先播放状态。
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

  Future<void> _load({bool reset = false}) async {
    if (_loadingMore || _end) return;
    final seq = ++_seq;
    if (reset) {
      _releasePreload();
      for (final c in _controllers.values) {
        c.dispose();
      }
      _controllers.clear();
      _prepared.clear();
      _prepFutures.clear();
      _preparedProxy.clear();
      _prepFuturesProxy.clear();
      _controllerProxy.clear();
      _preferProxy.clear();
      _retrying.clear();
      setState(() {
        _initialLoading = true;
        _failed = false;
        _items.clear();
        _page = 1;
        _end = false;
        _routeTag.clear();
        _notice.clear();
        _nonPlayable.clear();
        _nonPlayableHint.clear();
      });
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final r = await MediaHubApi.instance.recFeed(page: _page, size: 20);
      if (!mounted || seq != _seq) return;
      final seen = _items.map((e) => '${e.src}/${e.id}').toSet();
      final add = <MediaItem>[];
      for (final it in r.items) {
        final k = '${it.src}/${it.id}';
        if (seen.add(k)) add.add(it);
      }
      setState(() {
        _items.addAll(add);
        _initialLoading = false;
        _loadingMore = false;
        _end = r.items.isEmpty || add.isEmpty;
        _page += 1;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _items.isNotEmpty) {
          _ensure(_index, play: true);
          _prefetchAround(_index);
          _preloadNext(_index);
        }
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _initialLoading = false;
        _loadingMore = false;
        if (reset) _failed = true;
      });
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
    try {
      final preHint = galleryItemHint(it);
      if (preHint != null) {
        _markNonPlayable(i, preHint);
        return null;
      }
      final d = await MediaHubApi.instance.detail(it.src, it.id);
      final detailHint = unplayableDetailHint(d);
      if (detailHint != null) {
        _markNonPlayable(i, detailHint);
        return null;
      }
      final vid = d.id.isNotEmpty ? d.id : it.id;
      final epNo = d.eps.isNotEmpty && d.eps.first.ep > 0 ? d.eps.first.ep : 1;
      final info = await MediaHubApi.instance.playInfo(it.src, vid,
          ep: epNo,
          epid: d.lines.isNotEmpty ? d.lines.first['id'] : null,
          forceProxy: forceProxy,
          forceDirect: forceDirect);
      final p = _Prepared(it: it, vid: vid, epNo: epNo, info: info);
      if (!mounted) return p;
      (forceProxy ? _preparedProxy : _prepared)[i] = p;
      final label = info.route == 'proxy' ? '代理' : (info.route == 'local' ? '本地' : 'CDN');
      setState(() => _routeTag[i] = label);
      // 预热首片，不阻塞当前起播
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
    if (GlobalFeedPage.debugControllerFactory != null) return; // 测试注入时不触网
    // 预热与播放共用同一份代理缓存（LocalHlsProxy 内部按 BANDWIDTH/RESOLUTION 选子清单）
    await LocalHlsProxy.instance.warm(info.url, info.headers);
  }

  /// v4.6: 下一条真预加载 —— 提前创建并初始化静音控制器（预加载首帧/首片，不自动播）；
  /// 同一时刻只保留 1 个，其余条目仍只做 playInfo + 首片预热。
  void _preloadNext(int center) {
    if (!mounted) return;
    final target = center + 1;
    if (target < 0 || target >= _items.length || Privacy.enabled.value) {
      _releasePreload();
      return;
    }
    // 同一目标已预加载/正在预加载：保持现状，避免 loadMore 回调重复重建
    if (_preloadIndex == target && _preloadController != null) return;
    _releasePreload();
    final gen = _preloadGen;
    unawaited(_doPreloadNext(target, gen));
  }

  Future<void> _doPreloadNext(int target, int gen) async {
    try {
      final it = _items[target];
      final manual = RoutePrefs.videoSync(it.src) ?? await RoutePrefs.manualVideo(it.src);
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
      GlobalFeedPage.debugPreloadAlive++;
      if (GlobalFeedPage.debugPreloadAlive > GlobalFeedPage.debugPreloadPeak) {
        GlobalFeedPage.debugPreloadPeak = GlobalFeedPage.debugPreloadAlive;
      }
      final fut = () async {
        try {
          await c.setMuted(true);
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

  /// 取走当前预加载控制器（轮到它时直接起播）；不在预加载槽或已失效则返回 null。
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
    if (GlobalFeedPage.debugPreloadAlive > 0) GlobalFeedPage.debugPreloadAlive--;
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

  /// 释放预加载控制器（切条/离开/切 tab/后台/蒙眼时调用）。
  void _releasePreload() {
    _preloadGen++;
    final c = _preloadController;
    final pending = _preloadInit;
    _preloadController = null;
    _preloadIndex = null;
    _preloadInit = null;
    if (c == null) return;
    if (GlobalFeedPage.debugPreloadAlive > 0) GlobalFeedPage.debugPreloadAlive--;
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

  /// v4.3: playInfo 预取窗 3 —— 优先后面 3 条（当前页 +1/+2/+3），再补前 1 条；并发 2、切页失效。
  void _prefetchAround(int center) {
    final gen = ++_prefetchGen;
    final order = <int>[center + 1, center + 2, center + 3, center - 1];
    // 并发 2，当前页优先插队；切页后旧任务通过 gen 失效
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
    final f = GlobalFeedPage.debugControllerFactory;
    if (f != null) return f(url, headers);
    return MhVideoController.networkUrl(Uri.parse(url), httpHeaders: headers);
  }

  Future<void> _ensureInitialized(MhVideoController c) async {
    if (c.value.isInitialized) return;
    await c.initialize();
  }

  Future<({MhVideoController ctrl, bool proxy})> _initPlayback(
    MediaItem it, _Prepared p, {required bool initialProxy, required bool manualDirect}) async {
    final direct = _newController(p.info.url, p.info.headers);
    if (initialProxy || manualDirect) {
      await _ensureInitialized(direct);
      return (ctrl: direct, proxy: initialProxy);
    }
    // v4.2 真正竞速（first-ready wins）：2.5s 后拉起代理候选，先就绪者胜出，立即释放败者避免双音轨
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
          final pinfo = await MediaHubApi.instance.playInfo(it.src, p.vid, ep: p.epNo, forceProxy: true);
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
    final src = _items[i].src;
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
            // v4.6: 轮到预加载好的下一条，直接用它起播（首帧已就绪）
            created = pre.ctrl;
            route = pre.proxy ? 'proxy' : info.route;
            if (pre.proxy) _preferProxy.add(i);
            await created.setMuted(_muted);
            MediaHubApi.instance.reportRoute(it.src, 'video', route, DateTime.now().difference(t0).inMilliseconds, true,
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
            MediaHubApi.instance.reportRoute(it.src, 'video', route, DateTime.now().difference(t0).inMilliseconds, true,
                extra: {'kernel': created.kernel, 'open_ms': created.lastOpenMs, 'ready_ms': created.lastReadyMs});
          }
        } catch (_) {
          MediaHubApi.instance.reportRoute(it.src, 'video', route, DateTime.now().difference(t0).inMilliseconds, false);
          if (info.route == 'proxy' || manual == 'proxy') rethrow;
          if (mounted) setState(() => _notice[i] = 'CDN 失败，切换代理线路…');
          final t1 = DateTime.now();
          final pinfo = await MediaHubApi.instance.playInfo(it.src, p.vid, ep: p.epNo, forceProxy: true);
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
          MediaHubApi.instance.reportRoute(it.src, 'video', 'proxy', DateTime.now().difference(t1).inMilliseconds, true,
              extra: {'kernel': active0.kernel, 'open_ms': active0.lastOpenMs, 'ready_ms': active0.lastReadyMs, 'fallback': 1});
          route = 'proxy';
          _preferProxy.add(i);
          created = active0;
          // 不回写用户手动线路偏好：用户选的 direct 失败只在本次提示「已回落代理线路」，TTL 后仍重新探测
        }
        final active = created;
        unawaited(active.setLooping(true));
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
        active.addListener(() {
          if (!mounted || _controllers[i] != active) return;
          final v = active.value;
          if (v.hasError) {
            _scheduleRetry(i);
            return;
          }
          if (v.isInitialized && v.position.inSeconds > 0 && v.position.inSeconds % 2 == 0) {
            PlaybackResume.save(p.it.src, p.it.id, v.position, ep: p.epNo);
          }
        });
        _noticeTimers.remove(i)?.cancel();
        if (_notice[i] != null) {
          _noticeTimers[i] = Timer(const Duration(seconds: 4), () {
            if (mounted) setState(() => _notice.remove(i));
          });
        }
        c = active;
        // 续播：恢复上次进度（太短不恢复）；不阻塞起播
        try {
          final sec = await PlaybackResume.load(p.it.src, p.it.id, ep: p.epNo);
          if (sec > 3 && c.value.duration.inSeconds > sec + 2) {
            await c.seekTo(Duration(seconds: sec));
          }
        } catch (_) {}
      } catch (_) {
        try { await created?.dispose(); } catch (_) {}
        if (mounted) setState(() => _notice[i] = '播放失败 · 点击重试');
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
    final src = i >= 0 && i < _items.length ? _items[i].src : '';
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
    final next = !_muted;
    setState(() => _muted = next);
    final c = _controllers[i];
    if (c != null) await c.setMuted(next);
  }

  Future<void> _toggleLike(int i, {bool onlyAdd = false}) async {
    if (i < 0 || i >= _items.length) return;
    final it = _items[i];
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
        src: it.src,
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
    final c = _controllers[i];
    final p = _prepared[i] ?? _preparedProxy[i];
    final url = p?.info.url ?? feedFallbackPlayUrl(it.src, it.id);
    final pos = (c != null && c.value.isInitialized) ? c.value.position : Duration.zero;
    _pauseAllExcept(-1);
    _wasPlayingBeforeHide = true;
    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PlayerPage(
          url: url,
          title: it.title,
          sourceName: sourceLabel(it.src),
          src: it.src,
          id: it.id,
          headers: p?.info.headers ?? const {},
          route: (_controllerProxy[i] ?? false) ? 'proxy' : 'direct',
          initialPosition: pos,
          initialEp: p?.epNo ?? 1,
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
    // 同时存活 ≤3（当前页 ±1）；串行释放并清理预取缓存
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
    // 清理离当前页很远的准备缓存，避免随滑动无限增长
    _prepared.removeWhere((k, _) => (k - around).abs() > 6);
    _preparedProxy.removeWhere((k, _) => (k - around).abs() > 6);
    _prepFutures.removeWhere((k, _) => (k - around).abs() > 6);
    _prepFuturesProxy.removeWhere((k, _) => (k - around).abs() > 6);
  }

  void _onPageChanged(int i) {
    _savePosition(_index);
    _pauseAllExcept(i);
    setState(() => _index = i);
    _prefetchAround(i);
    // 等当前条的 _ensure 先取走预加载控制器，再为新的下一条建立预加载
    unawaited(_ensure(i, play: true).whenComplete(() {
      if (mounted && _index == i) _preloadNext(i);
    }));
    unawaited(_disposeFar(i));
    if (i >= _items.length - 3 && !_end && !_loadingMore) _load();
  }

  void _openDetail(MediaItem it) {
    final src = findSource(it.src) ??
        SourceDef(
          key: it.src,
          name: it.sub.isNotEmpty ? it.sub.split(' · ').first : it.src,
          group: '其他',
          desc: '',
          layout: 'poster',
          ratio: 'video',
          actions: const ['筛选', '收藏', '我的'],
          tabs: const [TabDef('new', '最新')],
        );
    _controllers[_index]?.pause();
    _releasePreload();
    _wasPlayingBeforeHide = true;
    Navigator.of(context)
        .push(CupertinoPageRoute(builder: (_) => DetailPage(source: src, item: it)))
        .then((_) {
      if (!mounted) return;
      _resumeForVisible();
      if (mounted) _ensure(_index, play: true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Privacy.enabled.removeListener(_onPrivacyChanged);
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
    final scaffold = Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (_initialLoading)
            const Center(child: CupertinoActivityIndicator(radius: 16, color: Colors.white))
          else if (_failed && _items.isEmpty)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('推荐流加载失败', style: TextStyle(color: Colors.white70, fontSize: 13)),
                  const SizedBox(height: 10),
                  CupertinoButton(
                    color: AppColors.brand,
                    onPressed: () => _load(reset: true),
                    child: const Text('重试', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            )
          else if (_items.isEmpty)
            const Center(child: Text('暂时没有推荐内容', style: TextStyle(color: Colors.white70)))
          else
            PageView.builder(
              controller: _pageController,
              scrollDirection: Axis.vertical,
              itemCount: _items.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (_, i) => ValueListenableBuilder<bool>(
                valueListenable: Privacy.enabled,
                builder: (_, priv, __) => _FeedSlide(
                item: _items[i],
                index: i,
                total: _items.length,
                controller: _controllers[i],
                liked: _liked.contains(i),
                privacy: priv,
                routeTag: _routeTag[i],
                notice: _notice[i],
                nonPlayable: _nonPlayable.contains(i),
                nonPlayableHint: _nonPlayableHint[i],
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
          if (_loadingMore)
            const Positioned(
              right: 14,
              bottom: 96,
              child: CupertinoActivityIndicator(radius: 10, color: Colors.white70),
            ),
          // 顶部：来源 + 搜索
          Positioned(
            left: 10,
            right: 10,
            top: MediaQuery.of(context).padding.top + 6,
            child: Row(
              children: [
                _topBtn(Icons.layers_outlined, '来源', widget.onOpenSources),
                const Spacer(),
                const PrivacyEyeButton(dark: true),
                const SizedBox(width: 6),
                _topBtn(Icons.search_rounded, '', widget.onSearch),
              ],
            ),
          ),
        ],
      ),
    );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppStatusBarStyle.light,
      child: scaffold,
    );
  }

  Widget _topBtn(IconData icon, String label, VoidCallback? onTap) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 9 : 11, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0x66000000),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0x22FFFFFF)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 18),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
            ],
          ],
        ),
      ),
    );
  }
}

class _FeedSlide extends StatelessWidget {
  final MediaItem item;
  final int index;
  final int total;
  final MhVideoController? controller;
  final bool liked;
  final bool privacy;
  final String? routeTag;
  final String? notice;
  final bool nonPlayable;
  final String? nonPlayableHint;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;
  final VoidCallback onToggleLike;
  final VoidCallback onDetail;
  final VoidCallback onFullscreen;
  final VoidCallback onRetry;
  final VoidCallback onSwitchRoute;
  final bool muted;
  final VoidCallback onToggleMute;

  const _FeedSlide({
    required this.item,
    required this.index,
    required this.total,
    required this.controller,
    required this.liked,
    this.privacy = false,
    this.routeTag,
    this.notice,
    this.nonPlayable = false,
    this.nonPlayableHint,
    required this.onTap,
    required this.onDoubleTap,
    required this.onToggleLike,
    required this.onDetail,
    required this.onFullscreen,
    required this.onRetry,
    required this.onSwitchRoute,
    this.muted = true,
    required this.onToggleMute,
  });

  @override
  Widget build(BuildContext context) {
    final img = MediaHubApi.coverUrl(item.src.isNotEmpty ? item.src : 'rec', item);
    final c = controller;
    final ready = c != null && c.value.isInitialized && !c.value.hasError;
    final playing = ready && c.value.isPlaying;
    final srcName = item.sub.isNotEmpty ? item.sub.split(' · ').first : sourceLabel(item.src);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onDoubleTap: onDoubleTap,
      child: _visual(context, img, c, ready, playing, srcName, privacy),
    );
  }

  Widget _visual(BuildContext context, String img, MhVideoController? c, bool ready, bool playing, String srcName, bool privacy) {
    return Stack(
        fit: StackFit.expand,
        children: [
          Container(color: const Color(0xFF0A1412)),
          if (privacy && img.isNotEmpty)
            PrivacyBlur(
              sigma: 10,
              child: RouteImage(src: item.src, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
            )
          else if (privacy)
            const SizedBox.shrink()
          else if (ready)
            FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: c!.value.size.width > 0 ? c.value.size.width : 1280,
                height: c.value.size.height > 0 ? c.value.size.height : 720,
                child: c.buildVideo(),
              ),
            )
          else if (img.isNotEmpty)
            RouteImage(src: item.src, url: img, fit: BoxFit.cover, errorWidget: const SizedBox.shrink()),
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
          if (notice != null || routeTag != null)
            Positioned(
              left: 14,
              top: MediaQuery.of(context).padding.top + 58,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (notice != null)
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
                          if (notice!.contains('中') || notice!.contains('切换'))
                            const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 1.5, color: Colors.white70))
                          else
                            const Icon(Icons.info_outline_rounded, size: 12, color: Colors.white70),
                          const SizedBox(width: 6),
                          Text(notice!, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  if (routeTag != null && notice == null)
                    GestureDetector(
                      onTap: onSwitchRoute,
                      child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0x99000000),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: routeTag == '代理' ? const Color(0x66FFD08A) : const Color(0x669FE3B4)),
                      ),
                      child: Text(
                        routeTag == '代理' ? '代理' : (routeTag == '本地' ? '本地' : 'CDN'),
                        style: TextStyle(color: routeTag == '代理' ? const Color(0xFFFFD08A) : const Color(0xFF9FE3B4), fontSize: 10, fontWeight: FontWeight.w700),
                      ),
                    ),
                    ),
                ],
              ),
            ),
          if (!playing && !nonPlayable)
            Center(
              child: InkWell(
                onTap: onRetry,
                customBorder: const CircleBorder(),
                child: Container(
                  width: 58,
                  height: 58,
                  decoration: const BoxDecoration(color: Color(0x77FFFFFF), shape: BoxShape.circle),
                  child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34),
                ),
              ),
            ),
          if (nonPlayable)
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
                      nonPlayableHint ?? '图集内容 · 点击查看详情',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
          Positioned(
            right: 12,
            bottom: 118,
            child: Column(
              children: [
                if (!nonPlayable) ...[
                  _sideAction(muted ? Icons.volume_off_rounded : Icons.volume_up_rounded, muted ? '静音' : '有声', Colors.white, onTap: onToggleMute, showLabel: !playing),
                  const SizedBox(height: 16),
                ],
                _sideAction(Icons.favorite_rounded, liked ? '已喜欢' : '喜欢', liked ? AppColors.accent : Colors.white, onTap: onToggleLike, showLabel: !playing),
                const SizedBox(height: 16),
                if (!nonPlayable) ...[
                  _sideAction(Icons.swap_horiz_rounded, '线路', Colors.white, onTap: onSwitchRoute, showLabel: !playing),
                  const SizedBox(height: 16),
                  _sideAction(Icons.fullscreen_rounded, '全屏', Colors.white, onTap: onFullscreen, key: const ValueKey('feed-fullscreen-btn'), showLabel: !playing),
                  const SizedBox(height: 16),
                ],
                _sideAction(Icons.info_outline_rounded, '详情', Colors.white, onTap: onDetail, showLabel: !playing),
              ],
            ),
          ),
          // 底部信息层（v4.9）：来源/序号/标题 + 进度条与时间（与详情页/播放器风格一致）
          Positioned(
            left: 0,
            right: 0,
            bottom: MediaQuery.of(context).padding.bottom,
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
                          Text('${index + 1} / $total', style: const TextStyle(color: Colors.white60, fontSize: 10)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      privacy
                          ? PrivacyBlur(sigma: 8, child: Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700, height: 1.35)))
                          : Text(item.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700, height: 1.35)),
                      // 播放时不显示操作提示（v4.9）
                      if (!playing) ...[
                        const SizedBox(height: 8),
                        Text(
                          nonPlayable ? '轻点查看详情 · 双击喜欢' : '上滑下一条 · 左右滑切换 · 轻点暂停 · 双击喜欢',
                          style: const TextStyle(color: Colors.white38, fontSize: 10),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                if (!privacy && ready)
                  FeedBottomControls(
                    controller: c!,
                    onFullscreen: onFullscreen,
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
  const FeedBottomControls({super.key, required this.controller, required this.onFullscreen});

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
            widget.controller.seekTo(Duration(milliseconds: (_dragRatio! * durMs).round()));
          }
          setState(() => _dragRatio = null);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // v4.3: 拖动中显示目标时间 / 百分比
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
                if (durMs > 0) widget.controller.seekTo(Duration(milliseconds: (v * durMs).round()));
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
  const _Prepared({required this.it, required this.vid, required this.epNo, required this.info});
}

/// 全屏回退地址：没有预解析结果时用裸 playUrl；走 m3u8 端点时显式 force_proxy=1
/// （与 PlayerPage 回落一致），避免后端又分回直连形成死循环。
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
/// 注意：fetching/transient/retryable 属于暂时态，不能永久锁成不可播，要保留重试。
String? unplayableDetailHint(MediaDetail d) {
  final transient = d.fetching || d.transient || d.retryable;
  // 真实不可播：下架(offline)/付费(paid)，或明确 playable=false 且非暂时态。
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



/// 推荐流手势判定（v4.3）：左右滑都进入详情，避免方向误判。
class FeedGestures {
  static const double swipeVelocity = 260;
  static bool isDetailSwipe(double velocity) => velocity.abs() > swipeVelocity;
}