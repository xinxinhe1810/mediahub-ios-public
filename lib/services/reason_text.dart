/// 失败原因 → 中文文案（与后端 REASON_NOTICES / Web 保持同一套）。
/// 任何页面都优先展示后端 notice，其次按 reason 给出具体文案，
/// 绝不使用「源站暂时无法访问」这类模糊笼统提示。
const Map<String, String> kReasonNotices = {
  'fetching': '正在从源站抓取，请稍后重试',
  'not_found': '源站找不到这条内容（可能已下架）',
  'timeout': '源站响应超时，请稍后重试',
  'upstream_error': '源站服务异常，请稍后重试',
  'network': '无法连接源站（网络不可达），请检查代理/线路',
  'parse_error': '源站页面结构有变化，解析失败',
  'source_closed': '源站已关闭 · 该源已下线，无法播放',
  'vip': '该内容需要 VIP 才能查看',
  'login': '源站需要登录后才能查看',
  'paid': '该内容为付费内容，需付费解锁',
  'no_play': '该来源只有图集/文章，不支持播放',
  'unsupported_play': '该来源不支持播放（插件未提供播放能力）',
  'no_video': '这条内容没有视频（图集/文章），无法播放',
  'local_missing': '本地文件不存在或已丢失',
  'empty': '',
  'ok': '',
};

String reasonNotice(String reason) => kReasonNotices['${reason.trim()}'] ?? '';

/// 错误文案：后端 notice 优先，其次 reason 映射，最后兜底 fallback。
String noticeForReason(String reason, {String notice = '', String fallback = ''}) {
  final n = notice.trim();
  if (n.isNotEmpty) return n;
  final r = reasonNotice(reason);
  if (r.isNotEmpty) return r;
  return fallback;
}

bool reasonRetryable(String reason) =>
    const {'fetching', 'timeout', 'upstream_error', 'network', 'parse_error'}.contains(reason.trim());

/// 播放解析失败文案（播放器/详情 toast 共用）。
String playReasonNotice(String reason) {
  switch (reason.trim()) {
    case 'local_missing':
      return '本地文件缺失，无法播放';
    case 'no_play':
    case 'unsupported_play':
    case 'no_video':
      return reasonNotice(reason);
    case 'not_found':
      return '找不到播放地址（内容可能已下架）';
    case 'source_closed':
      return '源站已关闭，无法播放';
    case 'vip':
    case 'login':
    case 'paid':
      return reasonNotice(reason);
    default:
      return reasonNotice(reason).isNotEmpty
          ? reasonNotice(reason)
          : '播放线路解析失败，请重试或换线路';
  }
}
