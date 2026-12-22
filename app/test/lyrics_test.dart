import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../lib/models/lyrics.dart';
import '../lib/player/player_service.dart';
import '../lib/widgets/lyrics_view.dart';

class _Player extends ChangeNotifier implements PlayerService {
  @override
  Duration position = Duration.zero;

  @override
  Future<void> seek(Duration value) async {
    position = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
    await player.seek(const Duration(seconds: 8));
    await tester.pump();
    await tester.pumpAndSettle();
    final followed = view.position.pixels;
    expect(followed, greaterThan(0));

    await tester.drag(find.byType(LyricsView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(find.text('Follow lyrics'), findsOneWidget);
    expect(view.position.pixels, greaterThan(followed));

    await tester.tap(find.text('Follow lyrics'));
    await tester.pumpAndSettle();
    expect(find.text('Follow lyrics'), findsNothing);
    expect(view.position.pixels, closeTo(followed, 1));
  });
}
