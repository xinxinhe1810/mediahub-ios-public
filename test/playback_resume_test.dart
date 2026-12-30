import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mediahub_app/services/playback_resume.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('续播位置保存与读取', () async {
    await PlaybackResume.save('tx', '1', const Duration(seconds: 42), force: true);
    expect(await PlaybackResume.load('tx', '1'), 42);
  });

  test('太短的进度不保存', () async {
    await PlaybackResume.save('tx', '2', const Duration(seconds: 2), force: true);
    expect(await PlaybackResume.load('tx', '2'), 0);
  });
}
