import 'package:mediahub_app/api/mediahub_api.dart';
Future<void> main() async {
  final s = await MediaHubApi.instance.fetchUiSources();
  print('ui sources=${s.length} gal=${s.any((x)=>x.key=='gal')}');
}
