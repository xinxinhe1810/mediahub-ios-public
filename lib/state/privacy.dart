import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Privacy {
  Privacy._();
  static const _key = 'mh_priv';
  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      enabled.value = p.getBool(_key) ?? false;
    } catch (_) {}
  }

  static Future<void> toggle(bool v) async {
    enabled.value = v;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_key, v);
    } catch (_) {}
  }
}
