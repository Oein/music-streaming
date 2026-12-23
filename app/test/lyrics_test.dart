import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../lib/api/api_client.dart';
import '../lib/models/lyrics.dart';
import '../lib/models/toss_panel_lyrics_motion.dart';
import '../lib/player/player_service.dart';
import '../lib/widgets/lyrics_view.dart';
import '../lib/widgets/karaoke_line.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  Duration position = Duration.zero;

  @override
  Duration get precisePosition => position;
  @override
  bool get hasContinuousPosition => false;
  @override
  Duration get duration => const Duration(seconds: 30);

  @override
  Future<void> seek(Duration value) async {
    position = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FramePlayer extends _Player {
  Duration framePosition = Duration.zero;
  int positionReads = 0;
  bool _playing = false;

  @override
  Duration get precisePosition {
    positionReads++;
    return framePosition;
  }

  @override
  bool get hasContinuousPosition => _playing;

  void setPlaying(bool playing) {
    _playing = playing;
    notifyListeners();
  }
}

class _AnnotationApi extends ApiClient {
  @override
  Future<Map<LyricLine, LyricAnnotation>> annotateLyrics(
    List<LyricLine> lines, {
    String pronunciation = 'none',
    String translation = '',
    bool estimate = false,
  }) async =>
      {
        for (final line in lines)
          line: LyricAnnotation.fromJson({
            if (pronunciation == 'furigana')
              'readings': [
                {'base': '未来', 'text': 'みらい'}
              ],
            if (translation == 'en') 'translation': 'Future',
            if (estimate)
              'syllables': [
                {'text': '未', 'startTime': 0, 'endTime': 700},
                {'text': '来', 'startTime': 700, 'endTime': 1400},
              ],
          }, line.text),
      };
}

void main() {
  test('LRC sorts repeated timestamps and applies offset', () {
    final lines = parseLyrics(synced: '''
[ar:가수]
[offset:+250]
[00:03.125][00:01.5]가사
[00:02.00]
''');
    expect(
        lines.map((line) => line.position!.inMilliseconds), [1250, 1750, 2875]);
    expect(lines.map((line) => line.text), ['가사', '', '가사']);
  });

  test('plain provider lyrics omit LRC metadata and keep annotations', () {
    final lines = parseLyrics(
      plain: '\uFEFF[ti:Title]\r\n[ar:Artist][al:Album]\r'
          '[au:Writer]\n[by:Contributor]\n[Chorus]\nLyric',
    );
    expect(lines.map((line) => line.text), ['[Chorus]', 'Lyric']);
    expect(lines.every((line) => line.position == null), isTrue);
  });

  test('timestamped metadata does not become a lyric or an interlude marker',
      () {
    final lines = parseLyrics(
      plain: '[00:00.00][ti:Title]\n[00:01.00][au:Writer]\n'
          '[00:04.00]Lyric\n[00:08.00]',
    );
    expect(lines.map((line) => line.text), ['Lyric', '']);
    expect(lines.first.position, const Duration(seconds: 4));
  });

  test('Enhanced LRC preserves inline times, offset and cleared text', () {
    final lines = parseLyrics(synced: '''
[offset:+100]
[00:02.00][00:06.00] <00:02.00>안<00:02.40>녕<00:02.95>
''');
    expect(lines.map((line) => line.text), ['안녕', '안녕']);
    expect(lines.first.endMs, 2850);
    expect(lines[1].segments.map((word) => (word.start, word.end)),
        [(0, 1), (1, 2)]);
    expect(lines[1].segments.map((word) => word.startMs), [5900, 6300]);
  });

  test('Lyricsfile preserves word bounds and falls back to LRC', () {
    final lines = parseLyrics(
      synced: '[00:02.00]Fallback',
      lyricsfile: '''
version: "1.0"
lines:
- text: 불빛을 따라
  start_ms: 2000
  end_ms: 4400
  words:
  - text: 불빛을
    start_ms: 2000
    end_ms: 2800
  - text: 따라
    start_ms: 3300
''',
    );
    expect(lines.single.text, '불빛을 따라');
    expect(lines.single.endMs, 4400);
    expect(lines.single.segments.map((word) => (word.start, word.end)),
        [(0, 3), (4, 6)]);
    expect(lines.single.segments.first.endMs, 2800);
    expect(
        parseLyrics(synced: '[00:02.00]Fallback', lyricsfile: '[').single.text,
        'Fallback');
  });

  testWidgets('switches from a timed karaoke line to standard lyrics on seek',
      (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    final lines = parseLyrics(synced: '''
[00:00.00]<00:00.00>안<00:00.40>녕<00:02.00>
[00:03.00]Standard line
''');
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerService>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(body: LyricsView(lines: lines)),
        ),
      ),
    );
    await player.seek(const Duration(milliseconds: 580));
    await tester.pumpAndSettle();
    expect(find.byType(KaraokeLine), findsOneWidget);
    expect(find.text('안녕'), findsOneWidget);
    expect(TossPanelLyricsMotion.segmentFill(400, 2000, 580), 0.12);

    await player.seek(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byType(KaraokeLine), findsNothing);
    expect(find.text('Standard line'), findsOneWidget);
  });

  testWidgets('offset shifts line cues and seeks alongside the file offset',
      (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    await player.seek(const Duration(seconds: 2));
    final lines = parseLyrics(synced: '''
[offset:+200]
[00:02.00]<00:02.00>One <00:02.60>line<00:03.00>
[00:04.00]Second
''');
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerService>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(body: LyricsView(lines: lines, offsetMs: 400)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(KaraokeLine), findsNothing);
    await player.seek(const Duration(milliseconds: 2300));
    await tester.pumpAndSettle();
    expect(tester.widget<KaraokeLine>(find.byType(KaraokeLine)).offsetMs, 400);
    await tester.tap(find.text('One line'));
    expect(player.position, const Duration(milliseconds: 2200));
  });

  testWidgets('tapping a lyric displaced by the intro seeks to that line',
      (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    var menusOpened = 0;
    final lines = parseLyrics(synced: '''
[00:12.00]First line
[00:16.00]Second line
[00:20.00]Third line
''');
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerService>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(
            body: LyricsView(
              lines: lines,
              offsetMs: 250,
              onMenu: () => menusOpened++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final intro = find.bySemanticsLabel('Instrumental break');
    final firstLine = tester.getCenter(find.text('First line'));
    expect(intro, findsOneWidget);
    await tester.tapAt(tester.getCenter(intro));
    await tester.longPressAt(firstLine);
    await tester.tapAt(firstLine,
        kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    expect(menusOpened, 2);
    expect(player.position, Duration.zero);

    // The dots shift the first line below its original row bounds.
    await tester.tapAt(firstLine);
    await tester.pumpAndSettle();
    expect(player.position, const Duration(milliseconds: 12250));
    expect(intro, findsNothing);

    await tester.tapAt(tester.getCenter(find.text('Second line')),
        kind: PointerDeviceKind.mouse);
    expect(player.position, const Duration(milliseconds: 16250));
  });

  testWidgets('lyrics source comes after the last row and scrolls with it',
      (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    final lines = List.generate(
      25,
      (i) => LyricLine('Line ${i + 1}', Duration(seconds: i)),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerService>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(
              body: LyricsView(lines: lines, source: LyricsSource.lrclib)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final footer = find.text('Lyrics source · LRCLIB');
    final initialY = tester.getTopLeft(footer).dy;
    expect(initialY,
        greaterThan(tester.getBottomLeft(find.byType(LyricsView)).dy));
    expect(
        initialY, greaterThan(tester.getBottomLeft(find.text('Line 25')).dy));
    await tester.drag(find.byType(LyricsView), const Offset(0, -110));
    await tester.pumpAndSettle();
    expect(find.text('Follow lyrics'), findsOneWidget);
    final scroller = tester.state<ScrollableState>(find.byType(Scrollable));
    scroller.position.jumpTo(scroller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(footer).dy, lessThan(initialY));
    expect(tester.getTopLeft(footer).dy,
        greaterThan(tester.getBottomLeft(find.text('Line 25')).dy));
  });

  testWidgets(
      'furigana and translation keep karaoke timing and the seek target',
      (tester) async {
    final player = _Player()..position = const Duration(milliseconds: 300);
    final api = _AnnotationApi();
    addTearDown(player.dispose);
    addTearDown(api.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<PlayerService>.value(
      value: player,
      child: MaterialApp(
          home: Scaffold(
              body: LyricsView(
        api: api,
        lines: const [LyricLine('未来', Duration.zero)],
        offsetMs: 200,
        pronunciation: 'furigana',
        translation: 'en',
        estimateTiming: true,
      ))),
    ));
    await tester.pumpAndSettle();
    final kanji = find.text('未来');
    final furigana = find.text('みらい');
    expect(tester.getCenter(kanji).dy,
        closeTo(tester.getCenter(find.byType(LyricsView)).dy, 0.1));
    expect(tester.getBottomLeft(furigana).dy,
        lessThanOrEqualTo(tester.getTopLeft(kanji).dy));
    expect(tester.getTopLeft(find.text('Future')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(kanji).dy));
    expect(tester.widget<KaraokeLine>(find.byType(KaraokeLine)).line.segments,
        hasLength(2));
    await tester.tap(furigana);
    expect(player.position, const Duration(milliseconds: 200));
  });

  testWidgets('intro and interlude share the first lyric row anchor',
      (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    final lines = parseLyrics(synced: '''
[00:12.00]First line
[00:16.00]Second line
[00:19.00]
[00:27.00]Third line
''');
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerService>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(body: LyricsView(lines: lines)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final gap = find.bySemanticsLabel('Instrumental break');
    expect(gap, findsOneWidget);
    final introTop = tester.getTopLeft(gap).dy;
    final center = tester.getCenter(find.byType(LyricsView)).dy;
    expect(tester.getCenter(gap).dy, closeTo(center, 1));
    expect(
        tester.getTopLeft(find.text('First line')).dy, greaterThan(introTop));

    await player.seek(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    expect(gap, findsNothing);
    expect(tester.getCenter(find.text('First line')).dy, closeTo(center, 1));

    await player.seek(const Duration(seconds: 23));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final openingHeight = tester.getSize(gap).height;
    await tester.pumpAndSettle();
    expect(gap, findsOneWidget);
    expect(tester.getSize(gap).height, greaterThan(openingHeight));
    expect(tester.getCenter(gap).dy, closeTo(center, 1));

    await player.seek(const Duration(seconds: 27));
    await tester.pumpAndSettle();
    expect(gap, findsNothing);
    expect(tester.getCenter(find.text('Third line')).dy, closeTo(center, 1));
  });

  testWidgets('intro dots repaint between player updates and stop when paused',
      (tester) async {
    final player = _FramePlayer();
    addTearDown(player.dispose);
    await tester.pumpWidget(ChangeNotifierProvider<PlayerService>.value(
      value: player,
      child: const MaterialApp(
        home: Scaffold(
          body: LyricsView(
              lines: [LyricLine('First line', Duration(seconds: 12))]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Instrumental break'), findsOneWidget);
    player.setPlaying(true);
    await tester.pump();

    for (final time in [16, 32, 48]) {
      final before = player.positionReads;
      player.framePosition = Duration(milliseconds: time);
      await tester.pump(const Duration(milliseconds: 16));
      expect(player.positionReads, greaterThan(before));
    }
    expect(player.position, Duration.zero);

    player.setPlaying(false);
    await tester.pumpAndSettle();
    final pausedReads = player.positionReads;
    await tester.pump(const Duration(milliseconds: 48));
    expect(player.positionReads, pausedReads);
  });

  testWidgets('manual browsing can return to the playing line', (tester) async {
    final player = _Player();
    addTearDown(player.dispose);
    final lines = List.generate(
      30,
      (i) => LyricLine('Line ${i + 1}', Duration(seconds: i)),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerService>.value(
        value: player,
        child: MaterialApp(
          home: Scaffold(body: LyricsView(lines: lines)),
        ),
      ),
    );
    final view = tester.state<ScrollableState>(find.byType(Scrollable));
    Color? thumbColor() =>
        tester.widget<RawScrollbar>(find.byType(RawScrollbar)).thumbColor;
    expect(thumbColor(), Colors.transparent);
    await player.seek(const Duration(seconds: 8));
    await tester.pump();
    await tester.pumpAndSettle();
    final followed = view.position.pixels;
    expect(followed, greaterThan(0));

    await tester.drag(find.byType(LyricsView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(find.text('Follow lyrics'), findsOneWidget);
    expect(thumbColor(), isNot(Colors.transparent));
    expect(view.position.pixels, greaterThan(followed));

    await tester.tap(find.text('Follow lyrics'));
    await tester.pumpAndSettle();
    expect(find.text('Follow lyrics'), findsNothing);
    expect(thumbColor(), Colors.transparent);
    expect(view.position.pixels, closeTo(followed, 1));
  });

  testWidgets('focused lyrics center a wrapped line and limit surrounding rows',
      (tester) async {
    const focus =
        'A long lyric with enough words to wrap onto more than one line';
    final player = _Player()..position = const Duration(seconds: 3);
    addTearDown(player.dispose);
    final lines = List.generate(
        10, (i) => LyricLine(i == 3 ? focus : 'Line $i', Duration(seconds: i)));
    await tester.pumpWidget(ChangeNotifierProvider<PlayerService>.value(
      value: player,
      child: MaterialApp(
          home: Scaffold(
              body: Center(
                  child: SizedBox(
        width: 390,
        height: 560,
        child: LyricsView(lines: lines, contextLines: 1),
      )))),
    ));
    await tester.pumpAndSettle();
    double opacity(String text) => tester
        .widget<AnimatedOpacity>(find.ancestor(
          of: find.text(text),
          matching: find.byType(AnimatedOpacity),
        ))
        .opacity;
    expect(tester.getCenter(find.text(focus)).dy,
        closeTo(tester.getCenter(find.byType(LyricsView)).dy, 1));
    expect(opacity('Line 1'), 0);
    expect(opacity('Line 2'), 1);
    expect(opacity('Line 4'), 1);
    expect(opacity('Line 5'), 0);

    await tester.drag(find.byType(LyricsView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(find.text('Follow lyrics'), findsOneWidget);
    expect(opacity('Line 5'), 1);
  });
}
