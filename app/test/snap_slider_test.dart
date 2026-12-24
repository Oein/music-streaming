import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicplayer/widgets/snap_slider.dart';

void main() {
  testWidgets('snaps near a mark and moves freely elsewhere', (tester) async {
    tester.view.physicalSize = const Size(390, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var value = 1.0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => SnapSlider(
            label: 'Size',
            value: value,
            marks: {0.85: 'S', 1.0: 'M', 1.2: 'L'},
            onChanged: (v) => setState(() => value = v),
          ),
        ),
      ),
    ));
    final y = tester.getCenter(find.byType(Slider)).dy;
    double x(String mark) => tester.getCenter(find.text(mark)).dx;
    Future<void> tapAt(double x) async {
      await tester.tapAt(Offset(x, y));
      await tester.pumpAndSettle();
    }

    // Each label sits under its value, and nearby taps land exactly on it.
    for (final (mark, expected) in [('S', 0.85), ('L', 1.2), ('M', 1.0)]) {
      await tapAt(x(mark) + (mark == 'L' ? -6 : 6));
      expect(value, expected);
    }
    await tapAt((x('M') + x('L')) / 2);
    expect(value, closeTo(1.1, 0.005));
    expect(find.text('110%'), findsOneWidget);

    // Dragging and arrow keys can both leave a mark.
    await tapAt(x('M'));
    await tester.dragFrom(Offset(x('M'), y), const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(value, greaterThan(1.03));
    await tapAt(x('M'));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(value, greaterThan(1.0));
    expect(tester.takeException(), isNull);
  });
}
