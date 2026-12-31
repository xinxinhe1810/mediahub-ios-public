/// 应用版本/构建诊断信息（v4.3）。
/// 版本号与构建号对齐 pubspec.yaml（不引第三方依赖，避免离线构建风险）；
/// Git 短 hash 与构建时间可在构建时用 --dart-define 注入：
///   flutter build ios --dart-define=GIT_HASH=$(git rev-parse HEAD) --dart-define=BUILD_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)
class AppInfo {
  static const String version = '1.0.0';
  static const String buildNumber = '1';

  static const String gitHash = String.fromEnvironment('GIT_HASH', defaultValue: '');
  static const String buildTime = String.fromEnvironment('BUILD_TIME', defaultValue: '');

  static String get shortGit {
    final h = gitHash.trim();
    if (h.isEmpty) return 'local';
    return h.length > 7 ? h.substring(0, 7) : h;
  }

  static String get buildTimeText {
    final t = buildTime.trim();
    return t.isEmpty ? '未注入' : t;
  }

  static String get versionLabel => '$version ($buildNumber)';
  static String get buildLabel => 'Git ${shortGit} · 构建 ${buildTimeText}';

  /// 一键复制的诊断文本（长按设置页版本信息条目）。
  static String diagnostics(String baseUrl) {
    final b = baseUrl.replaceAll(RegExp(r'/+$'), '');
    return 'MediaHub iOS ${versionLabel}\n'
        '后端：$b\n'
        'Git：$shortGit\n'
        '构建：$buildTimeText';
  }
}
