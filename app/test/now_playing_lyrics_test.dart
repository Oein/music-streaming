import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';

import '../lib/api/api_client.dart';
import '../lib/favorites/favorites_service.dart';
import '../lib/models/lyrics.dart';
import '../lib/models/models.dart';
import '../lib/player/player_service.dart';
import '../lib/remote/remote_service.dart';
import '../lib/screens/now_playing_screen.dart';
import '../lib/settings/settings_service.dart';

class _Api extends ApiClient {
  _Api(this.lrc);

  final String? lrc;

  @override
  Future<LyricsData> lyrics(int trackId) async =>
      (synced: lrc, plain: null, lyricsfile: null, source: LyricsSource.lrclib);

  @override
  Future<List<LyricMatch>> searchLyrics(String query) async => const [
        LyricMatch(
          id: 4,
          title: 'Matched recording',
          artist: 'Artist',
          album: 'Album',
          duration: Duration(seconds: 55),
          synced: true,
        ),
      ];

  @override
  Future<LyricsData> saveLyrics(
    int trackId, {
    String? lrc,
    int? lrclibId,
  }) async {
    expect(trackId, 1);
    expect(lrclibId, 4);
    return (
      synced: '[00:00.00]Matched lyric',
      plain: null,
      lyricsfile: null,
      source: LyricsSource.lrclib
    );
  }
}

class _Player extends ChangeNotifier implements PlayerService {
  @override
  final Track currentTrack =
      Track(id: 1, title: 'Track', format: 'wav', duration: 55);
  @override
  Duration get position => const Duration(seconds: 1);
  @override
  Duration get duration => const Duration(seconds: 55);
  @override
  LoopMode get loopMode => LoopMode.off;
  @override
  bool get shuffleEnabled => false;
  @override
  bool get isPlaying => false;
  @override
  bool get isBuffering => false;
  @override
  double get volume => 0.5;
  @override
  List<Track> get queue => [currentTrack];
  @override
  int get currentIndex => 0;

  @override
  Future<void> togglePlay() async {}
  @override
  Future<void> toggleShuffle() async {}
  @override
  Future<void> cycleLoop() async {}
  @override
  Future<void> next() async {}
  @override
  Future<void> previous() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _mount(WidgetTester tester, {String? lrc}) async {
  tester.view.physicalSize = const Size(390, 820);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final api = _Api(lrc);
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<ApiClient>(create: (_) => api),
      ChangeNotifierProvider<PlayerService>(create: (_) => _Player()),
      ChangeNotifierProvider(create: (_) => RemoteService(api)),
      ChangeNotifierProvider(create: (_) => FavoritesService(api)),
      ChangeNotifierProvider(create: (_) => SettingsService()),
    ],
    child: const MaterialApp(home: NowPlayingScreen()),
  ));
}

void main() {
  testWidgets('cover switches between lyrics and album with a transition',
      (tester) async {
    await _mount(tester, lrc: '[00:00.00]A lyric');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Enlarge album cover'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('A lyric'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsNothing);

    await tester.tap(find.byTooltip('Show lyrics').last);
    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unavailable lyrics menu can match an online result',
      (tester) async {
    await _mount(tester);
    await tester.pumpAndSettle();
    final lyricsButton = find.byTooltip('No lyrics available');
    await tester.tap(lyricsButton);
    await tester.pumpAndSettle();
    expect(find.text('Import LRC file'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.longPress(lyricsButton);
    await tester.pumpAndSettle();
    expect(find.text('Import LRC file'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(lyricsButton,
        buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('Import LRC file'), findsOneWidget);

    await tester.tap(find.text('Find lyrics online'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Matched recording'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use lyrics'));
    await tester.pumpAndSettle();
    expect(find.text('Matched lyric'), findsOneWidget);
    expect(find.text('Lyrics source · LRCLIB'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
