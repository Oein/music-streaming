import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicplayer/api/api_client.dart';
import 'package:musicplayer/cache/audio_cache_service.dart';
import 'package:musicplayer/favorites/favorites_service.dart';
import 'package:musicplayer/models/models.dart';
import 'package:musicplayer/remote/device_picker.dart';
import 'package:musicplayer/remote/remote_service.dart';
import 'package:musicplayer/screens/track_actions.dart';
import 'package:musicplayer/settings/settings_service.dart';
import 'package:musicplayer/widgets/app_sheet.dart';
import 'package:provider/provider.dart';

final _track = Track(id: 1, title: 'Song', artist: 'Artist', format: 'flac');

// A phone with a status bar / notch on top and a navigation bar at the bottom.
const _top = 40.0;
const _bottom = 48.0;

Future<void> _pumpApp(
  WidgetTester tester, {
  required Size size,
  required Future<void> Function(BuildContext) open,
  EdgeInsets insets = const EdgeInsets.only(top: _top, bottom: _bottom),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = FakeViewPadding(
      left: insets.left,
      top: insets.top,
      right: insets.right,
      bottom: insets.bottom);
  addTearDown(tester.view.reset);

  final api = ApiClient();
  final cache = AudioCacheService(api, SettingsService());
  final dir = Directory.systemTemp.createTempSync('sheet_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  await tester.runAsync(() => cache.init(directory: dir));

  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: api),
      ChangeNotifierProvider.value(value: cache),
      ChangeNotifierProvider(create: (_) => FavoritesService(api)),
      ChangeNotifierProvider(create: (_) => RemoteService(api)),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
                onPressed: () => open(context), child: const Text('open')),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('track actions fit a short phone, clear of the system bars',
      (tester) async {
    // 360x640 with a 48px navigation bar: the stock sheet (9/16 height cap)
    // overflowed here and hid the last action — Download.
    const size = Size(360, 640);
    await _pumpApp(tester,
        size: size, open: (c) => showTrackActions(c, _track));

    expect(tester.takeException(), isNull);
    final download = find.widgetWithText(ListTile, 'Download');
    expect(download, findsOneWidget);
    expect(tester.getRect(download).bottom,
        lessThanOrEqualTo(size.height - _bottom));
    expect(tester.getRect(find.widgetWithText(ListTile, 'Song')).top,
        greaterThanOrEqualTo(_top));
    // The sheet surface itself still reaches the bottom edge.
    expect(tester.getRect(find.byType(BottomSheet)).bottom, size.height);
  });

  testWidgets('in landscape the actions scroll and avoid the side notch',
      (tester) async {
    const size = Size(740, 360);
    const insets = EdgeInsets.only(left: 44, bottom: 21);
    await _pumpApp(tester,
        size: size, insets: insets, open: (c) => showTrackActions(c, _track));

    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.widgetWithText(ListTile, 'Like')).left,
        greaterThanOrEqualTo(insets.left));

    // The header stays put; the last action is reached by scrolling.
    await tester.scrollUntilVisible(
        find.widgetWithText(ListTile, 'Download'), 60,
        scrollable: find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.widgetWithText(ListTile, 'Download')).bottom,
        lessThanOrEqualTo(size.height - insets.bottom));
    expect(find.widgetWithText(ListTile, 'Song'), findsOneWidget);
  });

  testWidgets('a long list scrolls instead of overflowing', (tester) async {
    const size = Size(360, 640);
    await _pumpApp(
      tester,
      size: size,
      open: (c) => showAppSheet<void>(
        c,
        header: const ListTile(title: Text('Add to playlist')),
        children: (_) => [
          for (var i = 0; i < 40; i++) ListTile(title: Text('Playlist $i')),
        ],
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text('Add to playlist')).top,
        greaterThanOrEqualTo(_top));
    await tester.scrollUntilVisible(find.text('Playlist 39'), 300,
        scrollable: find.descendant(
            of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('Playlist 39')).bottom,
        lessThanOrEqualTo(size.height - _bottom));
  });

  testWidgets('device picker stays above the navigation bar', (tester) async {
    const size = Size(360, 640);
    await _pumpApp(tester, size: size, open: showDevicePicker);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text('No other devices online.')).bottom,
        lessThanOrEqualTo(size.height - _bottom));
  });
}
