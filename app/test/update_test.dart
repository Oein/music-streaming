import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:musicplayer/settings/settings_service.dart';
import 'package:musicplayer/update/sandbox_migration.dart';
import 'package:musicplayer/update/update_dialog.dart';
import 'package:musicplayer/update/update_installer.dart';
import 'package:musicplayer/update/update_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeInstaller implements UpdateInstaller {
  final installed = <String>[];
  @override
  Future<void> install(File package, String version) async =>
      installed.add('$version:${await package.readAsString()}');
}

const _package = 'new app';

http.Client _github({
  String tag = 'v0.5.0',
  List<String> assets = const ['music.apk', 'MusicPlayer.dmg'],
  String served = _package,
  void Function()? onDownload,
}) =>
    MockClient((request) async {
      if (request.url.host == 'api.github.com') {
        return http.Response(
            jsonEncode({
              'tag_name': tag,
              'html_url': 'https://github.com/x/releases/tag/$tag',
              'body':
                  '## Fixes\n\n- **Bold** text\n\n**Full Changelog**: https://github.com/x',
              'assets': [
                for (final name in assets)
                  {
                    'name': name,
                    'state': 'uploaded',
                    'size': _package.length,
                    'digest': 'sha256:${sha256.convert(utf8.encode(_package))}',
                    'browser_download_url': 'https://github.com/x/$name',
                  }
              ],
            }),
            200);
      }
      onDownload?.call();
      return http.Response(served, 200);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('update_test');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  UpdateService service(http.Client client,
          {UpdateInstaller? installer, String current = '0.4.7'}) =>
      UpdateService(SettingsService(),
          currentVersion: current,
          client: client,
          installer: installer,
          tempDir: () async => tmp,
          platform: TargetPlatform.android,
          web: false);

  test('versions compare numerically', () {
    expect(isNewerVersion('0.4.10', '0.4.9'), isTrue);
    expect(isNewerVersion('1.0', '0.9.9'), isTrue);
    expect(isNewerVersion('0.4.7', '0.4.7+11'), isFalse);
    expect(isNewerVersion('0.4.6', '0.4.7'), isFalse);
  });

  test('offers a release only when newer and built for this platform',
      () async {
    final newer = service(_github());
    await newer.check();
    expect(newer.available?.version, '0.5.0');
    expect(newer.available?.notes, 'Fixes\n\n- Bold text');

    final same = service(_github(), current: '0.5.0');
    await same.check();
    expect(same.available, isNull);
    expect(same.checked, isTrue);

    final apkPending = service(_github(assets: ['MusicPlayer.dmg']));
    await apkPending.check();
    expect(apkPending.available, isNull);
    expect(apkPending.error, isNull);
  });

  test('only a check the user asked for reports its failure', () async {
    final offline = service(MockClient((_) async => http.Response('', 503)));
    await offline.check(silent: true);
    expect(offline.error, isNull);
    await offline.check();
    expect(offline.error, contains('503'));
  });

  test('installs a verified package and reuses it on a second try', () async {
    var downloads = 0;
    final installer = _FakeInstaller();
    final updates =
        service(_github(onDownload: () => downloads++), installer: installer);
    await updates.check();
    await updates.apply();
    await updates.apply();
    expect(updates.error, isNull);
    expect(installer.installed, ['0.5.0:$_package', '0.5.0:$_package']);
    expect(downloads, 1);
  });

  test('never installs a package with the wrong checksum', () async {
    final installer = _FakeInstaller();
    final updates = service(_github(served: 'bad app'), installer: installer);
    await updates.check();
    await updates.apply();
    expect(installer.installed, isEmpty);
    expect(updates.error, contains('damaged'));
    expect(updates.busy, isFalse);
    expect(Directory('${tmp.path}/updates').listSync(), isEmpty);
  });

  group('macOS', () {
    late Directory app;
    late File dmg;
    late List<String> commands;
    setUp(() {
      app = Directory('${tmp.path}/Applications/musicplayer.app')
        ..createSync(recursive: true);
      File('${app.path}/version').writeAsStringSync('old');
      dmg = File('${tmp.path}/MusicPlayer.dmg')..writeAsStringSync('dmg');
      commands = [];
    });

    MacUpdateInstaller installer(
            {String? failing, void Function(String, String)? relaunch}) =>
        MacUpdateInstaller(
          bundlePath: app.path,
          run: (command, args) async {
            final name = command.split('/').last;
            commands.add('$name ${args.first}');
            if (name == failing) return ProcessResult(0, 1, '', 'broken');
            if (name == 'ditto') {
              Directory(args[1]).createSync();
              File('${args[1]}/version').writeAsStringSync('new');
            }
            return ProcessResult(0, 0, '', '');
          },
          relaunch: (bundle, old) async => relaunch?.call(bundle, old),
        );

    String version() => File('${app.path}/version').readAsStringSync();

    test('swaps the bundle and relaunches it', () async {
      String? relaunched, kept;
      await installer(relaunch: (b, o) => (relaunched, kept) = (b, o))
          .install(dmg, '0.5.0');
      expect(version(), 'new');
      expect(relaunched, app.path);
      expect(File('$kept/version').readAsStringSync(), 'old');
      expect(commands, contains('hdiutil detach'));
    });

    test('keeps the old app when the new one fails verification', () async {
      var relaunched = false;
      await expectLater(
          installer(failing: 'codesign', relaunch: (_, __) => relaunched = true)
              .install(dmg, '0.5.0'),
          throwsA(isA<UpdateException>()));
      expect(version(), 'old');
      expect(relaunched, isFalse);
      expect(app.parent.listSync(), hasLength(1));
      expect(commands, contains('hdiutil detach'));
    });

    test('refuses to update an app running from the disk image', () async {
      await expectLater(
          MacUpdateInstaller(bundlePath: '/Volumes/MusicPlayer/musicplayer.app')
              .install(dmg, '0.5.0'),
          throwsA(isA<UpdateException>()));
    });

    test('data from the former sandbox moves over once', () async {
      SharedPreferences.setMockInitialValues({'settings_v1': 'current'});
      final container = Directory('${tmp.path}/container');
      File('${container.path}/Library/Preferences/com.example.musicplayer.plist')
          .createSync(recursive: true);
      File('${container.path}/Library/Application Support/'
          'com.example.musicplayer/audio_cache/7.mp3')
        ..createSync(recursive: true)
        ..writeAsStringSync('audio');
      const xml = '''
<dict>
	<key>NSNavLastRootDirectory</key>
	<data>AAAA</data>
	<key>flutter.auth_token</key>
	<string>a.b.c</string>
	<key>flutter.settings_v1</key>
	<string>former</string>
	<key>flutter.listen_outbox_v1</key>
	<string>[{"t":"A &amp;lt; B"}]</string>
</dict>''';
      final support = Directory('${tmp.path}/support');
      Future<void> migrate() => migrateFromMacSandbox(
          container: container, support: support, readPlist: (_) async => xml);
      await migrate();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('auth_token'), 'a.b.c');
      expect(prefs.getString('settings_v1'), 'current');
      expect(prefs.getString('listen_outbox_v1'), '[{"t":"A &lt; B"}]');
      expect(File('${support.path}/audio_cache/7.mp3').readAsStringSync(),
          'audio');

      // Logging out later must not bring the old session back.
      await prefs.remove('auth_token');
      await migrate();
      expect(prefs.getString('auth_token'), isNull);
    });
  });

  testWidgets('the dialog starts the update and shows a failure',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final updates = service(
        MockClient((r) => r.url.host == 'api.github.com'
            ? _github().get(r.url)
            : Future.error(const SocketException('offline'))),
        installer: _FakeInstaller());
    await tester.runAsync(updates.check);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: updates,
      child: const MaterialApp(home: Scaffold(body: UpdateDialog())),
    ));
    expect(find.text('Version 0.5.0 is available'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Update'));
      while (updates.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();
    expect(find.textContaining('could not be downloaded'), findsOneWidget);
    expect(find.text('Release page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
