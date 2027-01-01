class UiMemory {
  UiMemory._();
  static final Map<String, String> _tabs = {};
  static final Map<String, double> _scroll = {};
  static final Map<String, int> _feedIndex = {};

  static String _k(String src, String tab) => '$src|$tab';

  static String? tab(String src) => _tabs[src];
  static void saveTab(String src, String tab) => _tabs[src] = tab;

  /// 滚动偏移按 `源+tab` 分开记忆。
  static double scrollOf(String src, String tab) => _scroll[_k(src, tab)] ?? 0;
  static void saveScrollOf(String src, String tab, double offset) => _scroll[_k(src, tab)] = offset;

  /// 推荐流当前条目 index 按 `源+tab` 分开记忆。
  static int feedIndex(String src, String tab) => _feedIndex[_k(src, tab)] ?? 0;
  static void saveFeedIndex(String src, String tab, int index) => _feedIndex[_k(src, tab)] = index;

  // 兼容旧调用
  static double scroll(String src) => _scroll[src] ?? 0;
  static void saveScroll(String src, double offset) => _scroll[src] = offset;

  static void clearForTest() {
    _tabs.clear();
    _scroll.clear();
    _feedIndex.clear();
  }
}
