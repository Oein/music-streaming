import 'package:flutter_test/flutter_test.dart';
import 'package:musicplayer/settings/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('settings survive a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final a = SettingsService();
    await a.load();
    await a.update(forceAac: true, volume: 0.4);

    final b = SettingsService(); // fresh launch
    await b.load();
    expect(b.forceAac, isTrue);
    expect(b.volume, 0.4);
  });

  test('lyrics offsets persist separately by server and track', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService();
    await settings.setLyricsOffsetMs('https://one.example', 4, 350);
    await settings.setLyricsOffsetMs('https://two.example', 4, -200);
    await settings.setLyricsOffsetMs('https://one.example', 5, 100);
    await settings.setLyricsOffsetMs('https://one.example', 5, 0);

    final reloaded = SettingsService();
    await reloaded.load();
    expect(reloaded.lyricsOffsetMs('https://one.example', 4), 350);
    expect(reloaded.lyricsOffsetMs('https://two.example', 4), -200);
    expect(reloaded.lyricsOffsetMs('https://one.example', 5), 0);
  });
}
