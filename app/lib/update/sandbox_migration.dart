import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'update_installer.dart';

const _bundleId = 'com.example.musicplayer';
const _doneKey = 'sandbox_migrated_v1';

/// Releases up to 0.4.7 ran in the macOS App Sandbox, which keeps an app from
/// replacing itself. Outside it, preferences and offline tracks live
/// elsewhere, so carry them over once: the login, the settings, the unsent
/// listening history and the audio cache.
Future<void> migrateFromMacSandbox({
  Directory? container,
  Directory? support,
  Future<String> Function(File plist)? readPlist,
}) async {
  if (container == null) {
    if (kIsWeb || !Platform.isMacOS || UpdateInstaller.isSandboxed) return;
    container = Directory('${Platform.environment['HOME']}'
        '/Library/Containers/$_bundleId/Data');
  }
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_doneKey) == true) return;

    final plist =
        File('${container.path}/Library/Preferences/$_bundleId.plist');
    if (plist.existsSync()) {
      final values =
          parseFlutterStrings(await (readPlist ?? _plistAsXml)(plist));
      for (final e in values.entries) {
        if (!prefs.containsKey(e.key)) await prefs.setString(e.key, e.value);
      }
    }

    final from = Directory('${container.path}/Library/Application Support/'
        '$_bundleId/audio_cache');
    support ??= await getApplicationSupportDirectory();
    final to = Directory('${support.path}/audio_cache');
    if (from.existsSync() && !to.existsSync()) {
      support.createSync(recursive: true);
      from.renameSync(to.path);
    }
    await prefs.setBool(_doneKey, true);
  } catch (e) {
    // E.g. the user declined macOS's "access data from other apps" prompt.
    debugPrint('Sandbox data not migrated: $e');
  }
}

Future<String> _plistAsXml(File plist) async {
  final result = await Process.run(
      '/usr/bin/plutil', ['-convert', 'xml1', '-o', '-', plist.path]);
  if (result.exitCode != 0) throw Exception('plutil: ${result.stderr}');
  return result.stdout as String;
}

/// The string preferences written by shared_preferences (the app stores
/// nothing but strings), without their `flutter.` prefix.
@visibleForTesting
Map<String, String> parseFlutterStrings(String xml) => {
      for (final m
          in RegExp(r'<key>flutter\.([^<]*)</key>\s*<string>([^<]*)</string>')
              .allMatches(xml))
        _unescape(m[1]!): _unescape(m[2]!),
    };

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');
