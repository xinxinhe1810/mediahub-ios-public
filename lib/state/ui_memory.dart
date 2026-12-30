class UiMemory {
  UiMemory._();
  static final Map<String, String> _tabs = {};
  static final Map<String, double> _scroll = {};

  static String? tab(String src) => _tabs[src];
  static void saveTab(String src, String tab) => _tabs[src] = tab;
  static double scroll(String src) => _scroll[src] ?? 0;
  static void saveScroll(String src, double offset) => _scroll[src] = offset;
}
