import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../api/mediahub_api.dart';
import '../app_info.dart';
import '../services/cache_cleaner.dart';
import '../state/privacy.dart';
import '../state/server_config.dart';
import '../theme/tokens.dart';
import 'more_pages.dart';
import 'author_gallery_pages.dart';
import 'agg_search_page.dart';
import 'favorites_page.dart';
import 'history_page.dart';
import 'tags_pages.dart';

class ProfilePage extends StatefulWidget {
  final VoidCallback? onServerChanged;
  const ProfilePage({super.key, this.onServerChanged});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _clearing = false;
  int _cacheBytes = -1;

  @override
  void initState() {
    super.initState();
    _loadCacheUsage();
  }

  Future<void> _loadCacheUsage() async {
    final u = await CacheCleaner.usage();
    if (mounted) setState(() => _cacheBytes = u.imageBytes + u.videoBytes);
  }

  Future<void> _copyDiagnostics() async {
    await Clipboard.setData(ClipboardData(text: AppInfo.diagnostics(MediaHubApi.baseUrl)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('已复制版本与后端信息'),
      behavior: SnackBarBehavior.floating,
      duration: Duration(milliseconds: 1200),
    ));
  }

  /// 清除 App 内图片/视频缓存（不动 NAS 与后端）。
  Future<void> _clearCache() async {
    if (_clearing) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除图片/视频缓存', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        content: const Text(
          '仅清理本机 App 内的图片缓存、HLS 视频分片缓存与播放地址解析缓存，不会删除 NAS 上的文件或后端记录。',
          style: TextStyle(fontSize: 12, height: 1.5),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('立即清除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _clearing = true);
    final freed = await CacheCleaner.clearAll();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _cacheBytes = 0;
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('已清除缓存 ${CacheCleaner.formatBytes(freed)}（仅本机）'),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 1600),
    ));
  }

  void _openServerSettings() async {
    final changed = await Navigator.of(context).push<bool>(
      CupertinoPageRoute(builder: (_) => const ServerSettingsPage()),
    );
    if (changed == true && mounted) {
      setState(() {});
      widget.onServerChanged?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: const Text('我的', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [AppColors.brand600, AppColors.brand400]),
              borderRadius: BorderRadius.circular(22),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('MediaHub', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
                SizedBox(height: 4),
                Text('个人 iOS 客户端 · 暮山青', style: TextStyle(color: Colors.white70, fontSize: 11)),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _card('外观与主题', [
            _row(Icons.palette_outlined, '主题色', '暮山青'),
            _row(Icons.contrast_rounded, '外观', '跟随系统（待接入）'),
            ValueListenableBuilder<bool>(
              valueListenable: Privacy.enabled,
              builder: (context, priv, _) => _row(
                Icons.visibility_off_outlined,
                '隐私蒙眼',
                priv ? '已开启' : '关闭',
                trailing: Switch(
                  value: priv,
                  activeColor: AppColors.brand,
                  onChanged: (v) => Privacy.toggle(v),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          _card('关于与诊断（长按复制）', [
            _row(Icons.info_outline_rounded, 'App 版本', AppInfo.versionLabel, onLongPress: _copyDiagnostics),
            _row(Icons.dns_outlined, '后端地址', MediaHubApi.baseUrl, onLongPress: _copyDiagnostics),
            _row(Icons.commit_rounded, 'Git / 构建', AppInfo.buildLabel, onLongPress: _copyDiagnostics),
          ]),
          const SizedBox(height: 12),
          _card('服务', [
            _row(Icons.dns_outlined, 'MediaHub API', MediaHubApi.baseUrl, onTap: _openServerSettings),
            _row(Icons.photo_library_outlined, '图片缓存', '跟随 NAS 图片代理'),
            _row(Icons.cleaning_services_outlined, '清除图片/视频缓存', _clearing ? '清理中…' : (_cacheBytes >= 0 ? CacheCleaner.formatBytes(_cacheBytes) : '仅清本机缓存'), onTap: _clearing ? null : _clearCache),
          ]),
          const SizedBox(height: 12),
          _card('管理与记录', [
            _row(Icons.storage_outlined, '源站开关', '启停源站', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const SourcesPage()))),
            _row(Icons.extension_outlined, '插件与过滤', '插件启停', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const PluginsPage()))),
            _row(Icons.download_rounded, '下载记录', '任务进度', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const JobsPage()))),
            _row(Icons.subscriptions_outlined, '订阅追更', '新集自动入库', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const SubsPage()))),
            _row(Icons.auto_awesome_outlined, '洗版记录', '可洗版 / 洗版中', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const WashPage()))),
            _row(Icons.photo_library_outlined, '图集', '本地图集大图浏览', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const GalleryPage()))),
            _row(Icons.travel_explore_rounded, '聚合搜索', '插件 + 自建源并行搜', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const AggSearchPage()))),
            _row(Icons.tag_rounded, '标签广场', '全站 / 单源标签聚合', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const TagsPage()))),
            _row(Icons.filter_alt_outlined, '过滤词管理', '关键词过滤', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const FiltersPage()))),
            _row(Icons.history_rounded, '观看记录', '最近看过的', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const HistoryPage()))),
            _row(Icons.favorite_border_rounded, '喜欢 / 不喜欢', '管理我的清单', onTap: () => Navigator.of(context).push(CupertinoPageRoute(builder: (_) => const FavoritesPage()))),
          ]),
          const SizedBox(height: 12),
          _card('手势', [
            _row(Icons.swipe_rounded, '边缘右滑', '返回上一页（Cupertino 路由）'),
            _row(Icons.swipe_down_rounded, '下拉', '关闭播放器 / 图片'),
            _row(Icons.swipe_up_rounded, '上滑', '抖阴竖屏切下一条'),
          ]),
          const SizedBox(height: 20),
          const Center(child: Text('MediaHub iOS · 暮山青', style: TextStyle(fontSize: 10, color: AppColors.text3))),
        ],
      ),
    );
  }

  Widget _card(String title, List<Widget> rows) {
    return Container(
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18), border: Border.all(color: AppColors.border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 4),
            child: Text(title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text3)),
          ),
          ...rows,
        ],
      ),
    );
  }

  Widget _row(IconData icon, String label, String value, {VoidCallback? onTap, VoidCallback? onLongPress, Widget? trailing}) {
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFF0F4F2)))),
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(color: AppColors.brand50, borderRadius: BorderRadius.circular(9)),
              child: Icon(icon, size: 15, color: AppColors.brand),
            ),
            const SizedBox(width: 10),
            Text(label, style: const TextStyle(fontSize: 13)),
            const Spacer(),
            Flexible(
              child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AppColors.text3)),
            ),
            if (trailing != null) trailing,
            if (onTap != null) const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.text3),
          ],
        ),
      ),
    );
  }
}

/// 服务端配置：手动地址 + HGhub 风格配置链接/JSON 导入。
class ServerSettingsPage extends StatefulWidget {
  const ServerSettingsPage({super.key});

  @override
  State<ServerSettingsPage> createState() => _ServerSettingsPageState();
}

class _ServerSettingsPageState extends State<ServerSettingsPage> {
  late final TextEditingController _name;
  late final TextEditingController _base;
  late final TextEditingController _config;
  String _status = '';
  bool _busy = false;
  /// 当前配置的额外请求头（导入的 headers/Authorization），测试与保存都要带上。
  Map<String, String> _headers = {};
  /// _headers 所属的服务端地址：地址被改成别的服务器后必须清空，避免把 A 的 token 发给 B。
  String _headersBase = '';

  String _baseKey(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '';
    return ServerConfig.normalizeBase(s);
  }

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: ServerConfig.name);
    _base = TextEditingController(text: MediaHubApi.baseUrl);
    _config = TextEditingController();
    _headers = Map<String, String>.from(ServerConfig.headers);
    _headersBase = _baseKey(MediaHubApi.baseUrl);
    _base.addListener(_onBaseChanged);
  }

  void _onBaseChanged() {
    if (_headers.isEmpty) {
      _headersBase = _baseKey(_base.text);
      return;
    }
    final cur = _baseKey(_base.text);
    if (cur == _headersBase) return;
    setState(() {
      _headers = {};
      _headersBase = cur;
      _status = '已更改地址，已清除导入的请求头（可重新导入配置）';
    });
  }

  /// 只有与当前 base 匹配时才允许携带导入的 headers。
  Map<String, String> get _headersForCurrentBase {
    if (_headers.isEmpty) return const {};
    if (_headersBase.isEmpty || _headersBase != _baseKey(_base.text)) return const {};
    return Map<String, String>.from(_headers);
  }

  @override
  void dispose() {
    _base.removeListener(_onBaseChanged);
    _name.dispose();
    _base.dispose();
    _config.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    setState(() { _busy = true; _status = '正在读取配置…'; });
    try {
      final p = await ServerConfig.importFrom(_config.text);
      setState(() {
        _name.text = p.name;
        _headersBase = _baseKey(p.baseUrl);
        _base.text = p.baseUrl;
        _headers = Map<String, String>.from(p.headers);
        _status = '已解析配置：${p.baseUrl}${p.headers.isNotEmpty ? '（含请求头 ${p.headers.keys.join(', ')}）' : ''}';
      });
    } catch (e) {
      setState(() => _status = '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    final base = ServerConfig.normalizeBase(_base.text);
    final headers = _headersForCurrentBase;
    setState(() { _busy = true; _status = '正在连接 $base …'; });
    try {
      final r = await http.get(Uri.parse('$base/api/s/ui'), headers: headers).timeout(const Duration(seconds: 8));
      if (r.statusCode >= 200 && r.statusCode < 300) {
        setState(() => _status = '连接成功：HTTP ${r.statusCode}');
      } else {
        setState(() => _status = '连接失败：HTTP ${r.statusCode}');
      }
    } catch (e) {
      setState(() => _status = '连接失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final base = ServerConfig.normalizeBase(_base.text);
    if (base.isEmpty) {
      setState(() => _status = '服务端地址不能为空');
      return;
    }
    await ServerConfig.save(ServerProfile(
      name: _name.text.trim().isEmpty ? 'MediaHub' : _name.text.trim(),
      baseUrl: base,
      headers: _headersForCurrentBase,
    ));
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        surfaceTintColor: Colors.transparent,
        title: const Text('服务端配置', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _label('服务端名称'),
          _field(_name, hint: '例如：家里 MediaHub'),
          const SizedBox(height: 14),
          _label('服务端地址'),
          _field(_base, hint: 'http://127.0.0.1:8890', keyboardType: TextInputType.url),
          const SizedBox(height: 14),
          _label('配置链接 / JSON（HGhub 风格）'),
          _field(_config, hint: 'https://example.com/mediahub.json\n或 {"baseUrl":"https://...","token":"..."}', maxLines: 4),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _import,
                  child: const Text('导入配置'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _test,
                  child: const Text('测试连接'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_status.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
              child: Text(_status, style: const TextStyle(fontSize: 12, color: AppColors.text2)),
            ),
          FilledButton(
            onPressed: _busy ? null : _save,
            style: FilledButton.styleFrom(backgroundColor: AppColors.brand, minimumSize: const Size.fromHeight(46)),
            child: const Text('保存并应用'),
          ),
          const SizedBox(height: 16),
          const Text(
            '支持直接填写服务端地址，也支持粘贴 HGhub 风格的配置 JSON / 配置链接（baseUrl、server、url；可选 token/apiKey、headers）。配置保存后立即生效，无需重装。',
            style: TextStyle(fontSize: 11, color: AppColors.text3, height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6, left: 2),
        child: Text(t, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text3)),
      );

  Widget _field(TextEditingController c, {String? hint, int maxLines = 1, TextInputType? keyboardType}) {
    return TextField(
      controller: c,
      maxLines: maxLines,
      keyboardType: keyboardType,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: const TextStyle(fontSize: 12, color: AppColors.text3),
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.brand)),
      ),
    );
  }
}
