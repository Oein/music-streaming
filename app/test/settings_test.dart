import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicplayer/api/api_client.dart';
import 'package:musicplayer/cache/audio_cache_service.dart';
import 'package:musicplayer/main.dart';
import 'package:musicplayer/models/models.dart';
import 'package:musicplayer/player/player_service.dart';
import 'package:musicplayer/remote/device_identity.dart';
import 'package:musicplayer/screens/settings_screen.dart';
import 'package:musicplayer/settings/settings_service.dart';
import 'package:musicplayer/update/update_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends ChangeNotifier implements PlayerService {
  int toggles = 0;
  @override
  final Track currentTrack = Track(id: 1, title: 'Track', format: 'wav');
  @override
  Future<void> togglePlay() async => toggles++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('settings survive a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final a = SettingsService();
    await a.load();
    await a.update(
      forceAac: true,
      volume: 0.4,
      showLyricsByDefault: false,
      lyricsFontScale: 1.2,
      lyricsLineSpacing: 2,
      lyricsFullscreenDelay: 10,
      estimateLyricTiming: true,
      showLyricFurigana: false,
      lyricsPronunciation: 'hangul',
      lyricsTranslation: 'ko',
    );

    final b = SettingsService(); // fresh launch
    await b.load();
    expect(b.forceAac, isTrue);
    expect(b.volume, 0.4);
    expect(b.showLyricsByDefault, isFalse);
    expect(b.lyricsFontScale, 1.2);
    expect(b.lyricsLineSpacing, 2);
    expect(b.lyricsFullscreenDelay, 10);
    expect(b.estimateLyricTiming, isTrue);
    expect(b.showLyricFurigana, isFalse);
    expect(b.lyricsPronunciation, 'hangul');
    expect(b.lyricsTranslation, 'ko');
  });

  test('the former furigana option migrates to the ruby switch', () async {
    SharedPreferences.setMockInitialValues({
      'settings_v1': jsonEncode({'lyricsPronunciation': 'furigana'}),
    });
    final settings = SettingsService();
    await settings.load();
    expect(settings.showLyricFurigana, isTrue);
    expect(settings.lyricsPronunciation, 'none');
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

  testWidgets('tablet settings use a sidebar and open only one settings route',
      (tester) async {
    tester.view.physicalSize = const Size(768, 1024);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => settings),
        ChangeNotifierProvider(
            create: (_) => AudioCacheService(ApiClient(), settings)),
        ChangeNotifierProvider(create: (_) => UpdateService(settings)),
      ],
      child: MaterialApp(
          navigatorKey: navigator, home: const Scaffold(body: Text('Home'))),
    ));
    SettingsScreen.open(navigator.currentState!);
    SettingsScreen.open(navigator.currentState!);
    await tester.pumpAndSettle();

    final section = find.widgetWithText(ListTile, 'Lyrics');
    await tester.tap(section);
    await tester.pumpAndSettle();
    final pronunciation = find.text('Pronunciation below lyrics');
    expect(tester.getRect(pronunciation).left,
        greaterThan(tester.getRect(section).right));
    expect(find.text('Preload upcoming tracks'), findsNothing);
    await tester.tap(pronunciation);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Japanese in Hangul'));
    await tester.pumpAndSettle();
    expect(settings.lyricsPronunciation, 'hangul');
    expect(settings.showLyricFurigana, isTrue);

    tester.view.physicalSize = const Size(390, 820);
    await tester.pumpAndSettle();
    expect(section, findsNothing);
    expect(find.text('Preload upcoming tracks'), findsOneWidget);
    expect(tester.takeException(), isNull);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsNothing);
  });

  testWidgets('macOS menu command opens Settings and ignores repeats',
      (tester) async {
    final api = ApiClient();
    final settings = SettingsService();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => api),
        ChangeNotifierProvider(create: (_) => settings),
        ChangeNotifierProvider(create: (_) => AudioCacheService(api, settings)),
        ChangeNotifierProvider(create: (_) => UpdateService(settings)),
      ],
      child: MusicApp(identity: DeviceIdentity('test', 'Mac')),
    ));
    final message = const StandardMethodCodec()
        .encodeMethodCall(const MethodCall('openSettings'));
    for (var i = 0; i < 2; i++) {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'musicplayer/settings',
        message,
        null,
      );
    }
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant({TargetPlatform.macOS}));

  testWidgets('Space plays or pauses unless text is being typed',
      (tester) async {
    final player = _Player();
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ApiClient()),
        ChangeNotifierProvider<PlayerService>(create: (_) => player),
      ],
      child: MusicApp(identity: DeviceIdentity('test', 'Mac')),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField).at(1));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.toggles, 0);

    // A focused button must not swallow the shortcut.
    Focus.of(tester.element(find.text('Login'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.toggles, 1);

    // Routes pushed over home, such as Now Playing, get the shortcut too.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        body: TextButton(onPressed: () {}, child: const Text('Pushed')),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.toggles, 2);
    Focus.of(tester.element(find.text('Pushed'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.toggles, 3);

    // Back on home with nothing in particular focused.
    navigator.pop();
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.toggles, 4);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant({TargetPlatform.macOS}));
}
