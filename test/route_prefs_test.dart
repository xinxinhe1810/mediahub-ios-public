import 'package:flutter_test/flutter_test.dart';
import 'package:mediahub_app/services/route_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('手动线路偏好可保存和清除', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await RoutePrefs.manualVideo('tx'), isNull);
    await RoutePrefs.setManualVideo('tx', 'proxy');
    expect(await RoutePrefs.manualVideo('tx'), 'proxy');
    await RoutePrefs.setManualVideo('tx', 'direct');
    expect(await RoutePrefs.manualVideo('tx'), 'direct');
    await RoutePrefs.setManualVideo('tx', null);
    expect(await RoutePrefs.manualVideo('tx'), isNull);

    await RoutePrefs.setManualImg('hv', 'proxy');
    expect(await RoutePrefs.manualImg('hv'), 'proxy');
    await RoutePrefs.setManualImg('hv', null);
    expect(await RoutePrefs.manualImg('hv'), isNull);
  });
}
