import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/api/api_client.dart';
import '../lib/favorites/favorites_service.dart';
import '../lib/models/lyrics.dart';
import '../lib/models/models.dart';
import '../lib/player/player_service.dart';
import '../lib/remote/remote_service.dart';
import '../lib/screens/now_playing_screen.dart';
import '../lib/settings/settings_service.dart';
import '../lib/widgets/karaoke_line.dart';
import '../lib/widgets/lyrics_view.dart';
import '../lib/widgets/mini_player.dart';

class _Api extends ApiClient {
  _Api(this.lrc);

  final String? lrc;
  bool lyricsDisabled = false;

  @override
  Future<LyricsData> lyrics(int trackId) async => (
        synced: lyricsDisabled ? null : lrc,
        plain: null,
        lyricsfile: null,
        source: lyricsDisabled ? null : LyricsSource.lrclib,
        disabled: lyricsDisabled,
      );

  @override
  Future<Map<LyricLine, LyricAnnotation>> annotateLyrics(
    List<LyricLine> lines, {
    String pronunciation = 'none',
    String translation = '',
    bool estimate = false,
  }) async {
    const annotations = {
      'furigana': [
        {'base': '時間', 'text': 'じかん'},
        {'base': '虚', 'text': 'むな'},
        {'base': 'しくて', 'text': ''},
      ],
      'hangul': [
        {'base': '時間', 'text': '지칸'},
        {'base': '虚しくて', 'text': '무나시쿠테'},
      ],
    };
    return {
      for (final line in lines)
        if (line.text == '時間虚しくて')
          line: LyricAnnotation.fromJson(
              {'readings': annotations[pronunciation]}, line.text),
    };
  }

  @override
  Future<void> deleteLyrics(int trackId) async => lyricsDisabled = true;

  @override
  Future<void> restoreAutomaticLyrics(int trackId) async =>
      lyricsDisabled = false;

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
      source: LyricsSource.lrclib,
      disabled: false,
    );
  }
}

class _Player extends ChangeNotifier implements PlayerService {
  _Player({this.isPlaying = false});

  @override
  final Track currentTrack = Track(
      id: 1, title: 'Track', artist: 'Artist', format: 'wav', duration: 55);
  @override
  Duration get position => const Duration(seconds: 1);
  @override
  Duration get precisePosition => position;
  @override
  bool get hasContinuousPosition => false;
  @override
  Duration get duration => const Duration(seconds: 55);
  @override
  LoopMode get loopMode => LoopMode.off;
  @override
  bool get shuffleEnabled => false;
  @override
  final bool isPlaying;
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

Future<void> _mount(WidgetTester tester,
    {String? lrc,
    SettingsService? settings,
    TargetPlatform? platform,
    bool playing = false,
    Widget home = const NowPlayingScreen(),
    Size size = const Size(390, 820),
    FakeViewPadding padding = const FakeViewPadding()}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = padding;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPadding);
  final api = _Api(lrc);
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<ApiClient>(create: (_) => api),
      ChangeNotifierProvider<PlayerService>(
          create: (_) => _Player(isPlaying: playing)),
      ChangeNotifierProvider(create: (_) => RemoteService(api)),
      ChangeNotifierProvider(create: (_) => FavoritesService(api)),
      ChangeNotifierProvider(create: (_) => settings ?? SettingsService()),
    ],
    child: MaterialApp(
      theme: ThemeData(platform: platform),
      home: home,
    ),
  ));
}

void main() {
  testWidgets('furigana and timed Hangul appear together over the same lyrics',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService();
    await settings.update(lyricsPronunciation: 'hangul');
    await settings.setLyricsOffsetMs(null, 1, 150);
    await _mount(
      tester,
      settings: settings,
      platform: TargetPlatform.macOS,
      size: const Size(1440, 900),
      lrc: '[00:00.00]<00:00.00>時間<00:00.42>虚'
          '<00:00.90>し<00:00.98>く<00:01.28>て<00:01.63>',
    );
    await tester.pumpAndSettle();

    final ruby = tester.getCenter(find.text('じかん'));
    final original = tester.getCenter(find.text('時間'));
    final hangul = tester.getCenter(find.text('지칸'));
    expect(ruby.dx, closeTo(original.dx, 1));
    expect(hangul.dx, closeTo(original.dx, 1));
    expect(ruby.dy, lessThan(original.dy));
    expect(hangul.dy, greaterThan(original.dy));
    expect(original.dy,
        closeTo(tester.getCenter(find.byType(LyricsView)).dy, 1));

    final timed = tester.widgetList<KaraokeLine>(find.byType(KaraokeLine));
    for (final (text, start, end) in [('지칸', 0, 420), ('무나시쿠테', 420, 1630)]) {
      final word = timed.singleWhere((part) => part.line.text == text);
      expect(word.offsetMs, 150);
      expect(word.splitGlyphs, isFalse);
      expect(word.line.segments.single.startMs, start);
      expect(word.line.segments.single.endMs, end);
    }

    await settings.update(showLyricFurigana: false);
    await tester.pumpAndSettle();
    expect(find.text('じかん'), findsNothing);
    expect(find.text('지칸'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (size, padding) in [
    (const Size(851, 393), const FakeViewPadding(left: 40)),
    (const Size(568, 280), const FakeViewPadding(right: 36, bottom: 20)),
  ]) {
    testWidgets('landscape playback controls fit at $size', (tester) async {
      await _mount(tester,
          lrc: '[00:00.00]A lyric', size: size, padding: padding);
      await tester.pumpAndSettle();
      final cover = find.byTooltip('Enlarge album cover');
      final lyricPane = find.byType(LyricsView);
      expect(tester.getRect(cover).right,
          lessThan(tester.getRect(lyricPane).left));
      expect(tester.getCenter(find.text('A lyric')).dy,
          closeTo(tester.getCenter(lyricPane).dy, 1));

      void expectControlsInSafeArea() {
        final elapsed = tester.getRect(find.text('0:01'));
        final duration = tester.getRect(find.text('0:55'));
        expect(elapsed.left, greaterThanOrEqualTo(padding.left));
        expect(duration.right, lessThanOrEqualTo(size.width - padding.right));
        expect(duration.bottom, lessThan(size.height - padding.bottom - 12));
        expect(find.byIcon(Icons.play_arrow_rounded).hitTestable(),
            findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      expectControlsInSafeArea();
      await tester.tap(cover);
      await tester.pumpAndSettle();
      expectControlsInSafeArea();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'desktop puts the horizontal player and lyrics in separate halves',
      (tester) async {
    await _mount(tester,
        lrc: '[00:00.00]A lyric',
        size: const Size(1440, 900),
        platform: TargetPlatform.linux);
    await tester.pumpAndSettle();
    final cover = find.byTooltip('Enlarge album cover');
    final lyrics = find.byType(LyricsView);
    final elapsed = find.text('0:01');
    final duration = find.text('0:55');
    final volume = find.byIcon(Icons.volume_up_rounded);

    void expectSplit(double midpoint) {
      final art = tester.getRect(cover);
      expect(tester.getRect(elapsed).left, greaterThan(art.right));
      expect(tester.getRect(duration).right, lessThan(midpoint));
      expect(tester.getRect(lyrics).left, greaterThan(midpoint));
      expect(tester.getRect(volume).right, lessThan(art.left));
      expect(tester.getCenter(find.text('A lyric')).dy,
          closeTo(tester.getCenter(lyrics).dy, 1));
      expect(tester.takeException(), isNull);
    }

    expectSplit(720);
    tester.view.physicalSize = const Size(960, 480);
    await tester.pumpAndSettle();
    expectSplit(480);

    final splitCoverWidth = tester.getSize(cover).width;
    await tester.tap(cover);
    await tester.pumpAndSettle();
    final fullCover = find.descendant(
      of: find.byType(Hero),
      matching: find.byTooltip('Show lyrics'),
    );
    expect(lyrics, findsNothing);
    expect(tester.getSize(fullCover).width, greaterThan(splitCoverWidth));
    expect(volume, findsOneWidget);

    await tester.tap(fullCover);
    await tester.pumpAndSettle();
    expectSplit(480);

    tester.view.physicalSize = const Size(820, 480);
    await tester.pumpAndSettle();
    expect(
        tester.getRect(elapsed).top, greaterThan(tester.getRect(cover).bottom));
    expect(lyrics, findsOneWidget);
    expect(tester.getCenter(find.text('A lyric')).dy,
        closeTo(tester.getCenter(lyrics).dy, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('portrait lyrics keep the controls off the bottom edge',
      (tester) async {
    double gap() => 820 - tester.getRect(find.text('0:55')).bottom;
    await _mount(tester, lrc: '[00:00.00]A lyric');
    await tester.pumpAndSettle();
    final immersive = gap();
    expect(immersive, inInclusiveRange(40, 60));

    // A home indicator's inset is part of the gap rather than added to it.
    tester.view.padding = const FakeViewPadding(bottom: 30);
    await tester.pumpAndSettle();
    expect(gap(), closeTo(immersive, 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('line spacing widens the gap and keeps the current line centered',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService();
    await _mount(tester,
        lrc: '[00:00.00]One\n[00:20.00]Two', settings: settings);
    await tester.pumpAndSettle();
    double distance() =>
        tester.getCenter(find.text('Two')).dy -
        tester.getCenter(find.text('One')).dy;
    final normal = distance();
    await settings.update(lyricsLineSpacing: 3);
    await tester.pumpAndSettle();
    expect(distance(), greaterThan(normal + 10));
    expect(tester.getCenter(find.text('One')).dy,
        closeTo(tester.getCenter(find.byType(LyricsView)).dy, 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cover lands in Now Playing before lyrics take over',
      (tester) async {
    await _mount(tester,
        lrc: '[00:00.00]A lyric',
        home: const Scaffold(
            body: Align(
                alignment: Alignment.bottomCenter, child: MiniPlayer())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Track'));
    await tester.pump(); // builds offstage to measure the flight
    await tester.pump();

    // The lyrics are loaded at once, yet must not cut the flight short.
    final screen = find.byType(NowPlayingScreen);
    final route = ModalRoute.of(tester.element(screen))!;
    var frames = 0;
    while (true) {
      await tester.pump(const Duration(milliseconds: 16));
      if (route.animation!.isCompleted) break;
      expect(find.byType(LyricsView), findsNothing);
      frames++;
    }
    expect(frames, greaterThan(5));

    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsOneWidget);
    final cover = find.byTooltip('Enlarge album cover');
    expect(tester.getSize(cover), const Size(48, 48));

    // Closing starts from the lyrics layout instead of flipping back first.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(LyricsView), findsOneWidget);
    await tester.pumpAndSettle();
    expect(screen, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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

  for (final (size, platform) in [
    (const Size(390, 820), TargetPlatform.android),
    (const Size(851, 393), TargetPlatform.android),
    (const Size(1440, 900), TargetPlatform.macOS),
  ]) {
    testWidgets('shared elements glide between cover and lyrics at $size',
        (tester) async {
      await _mount(tester,
          lrc: '[00:00.00]A lyric', size: size, platform: platform);
      await tester.pumpAndSettle();
      // Where the glyphs are, not the possibly much wider box around them.
      Rect ink(String text) {
        final paragraph = tester.renderObject<RenderParagraph>(find
            .descendant(
                of: find.text(text).last, matching: find.byType(RichText))
            .last);
        final box = paragraph
            .getBoxesForSelection(
                TextSelection(baseOffset: 0, extentOffset: text.length))
            .single
            .toRect();
        return MatrixUtils.transformRect(paragraph.getTransformTo(null), box);
      }

      // Incoming copy of each element; it is the one painted while moving.
      Map<String, Rect> rects() => {
            'cover': tester.getRect(find
                .descendant(
                    of: find.byType(Hero), matching: find.byType(ClipRRect))
                .last),
            'title': ink('Track'),
            'artist': ink('Artist'),
            'play': tester.getRect(find.byIcon(Icons.play_arrow_rounded).last),
            'time': tester.getRect(find.text('0:01').last),
          };
      void expectSame(Map<String, Rect> a, Map<String, Rect> b, double by) {
        for (final key in a.keys) {
          expect((a[key]!.center - b[key]!.center).distance, lessThan(by),
              reason: '$key: ${a[key]} -> ${b[key]}');
        }
      }

      final lyrics = rects();
      await tester.tap(find.byTooltip('Enlarge album cover'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expectSame(rects(), lyrics, 8); // starts where it was

      // No jumps, neither on the way nor when turning back half-way.
      var previous = rects();
      Future<void> glide(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 8));
          expectSame(rects(), previous, size.longestSide * 0.12);
          previous = rects();
        }
      }

      await glide(20);
      expect((previous['cover']!.center - lyrics['cover']!.center).distance,
          greaterThan(20));
      await tester.tap(find.byIcon(Icons.lyrics_outlined).last);
      await glide(20);
      await tester.pumpAndSettle();
      expect(find.text('A lyric'), findsOneWidget);
      expectSame(rects(), lyrics, 0.01);
      expect(find.text('Track'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('lyrics timing previews changes and saves only on confirmation',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService();
    await _mount(tester, lrc: '[00:00.00]A lyric', settings: settings);
    await tester.pumpAndSettle();

    Future<void> openTiming() async {
      await tester.longPress(find.byTooltip('Hide lyrics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lyrics timing'));
      await tester.pumpAndSettle();
    }

    int viewOffset() =>
        tester.widget<LyricsView>(find.byType(LyricsView)).offsetMs;
    await openTiming();
    await tester.tap(find.byTooltip('Later by 100 ms'));
    await tester.pumpAndSettle();
    expect(viewOffset(), 100);
    expect(settings.lyricsOffsetMs(null, 1), 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(viewOffset(), 0);

    await openTiming();
    await tester.enterText(find.byType(TextField), '-350');
    await tester.pumpAndSettle();
    expect(viewOffset(), -350);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(viewOffset(), -350);
    expect(settings.lyricsOffsetMs(null, 1), -350);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deleting lyrics requires confirmation and can restore lookup',
      (tester) async {
    await _mount(tester, lrc: '[00:00.00]A lyric');
    await tester.pumpAndSettle();
    Future<void> openDelete() async {
      await tester.longPress(find.byTooltip('Hide lyrics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete lyrics'));
      await tester.pumpAndSettle();
    }

    await openDelete();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsOneWidget);
    await openDelete();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsNothing);

    await tester.tap(find.byTooltip('Lyrics removed'));
    await tester.pumpAndSettle();
    expect(find.text('Import LRC file'), findsOneWidget);
    await tester.tap(find.text('Restore automatic lyrics'));
    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('lyrics can open automatically after idle playback',
      (tester) async {
    final settings = SettingsService()
      ..showLyricsByDefault = false
      ..lyricsFullscreenDelay = 10;
    await _mount(tester,
        lrc: '[00:00.00]A lyric', settings: settings, playing: true);
    await tester.pumpAndSettle();
    expect(find.text('A lyric'), findsNothing);
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('A lyric'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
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
