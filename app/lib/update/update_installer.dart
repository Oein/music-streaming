import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A failure whose [message] is meant for the user.
class UpdateException implements Exception {
  final String message;
  const UpdateException(this.message);
  @override
  String toString() => message;
}

/// Hands a downloaded, already verified package to the operating system.
abstract class UpdateInstaller {
  /// Returns once the OS has taken over (Android's installer is showing), or
  /// never on macOS, where the app quits and the new version starts.
  Future<void> install(File package, String version);

  /// The installer for this device, or null when the app can't replace itself
  /// (iOS, web, sandboxed macOS debug builds).
  static UpdateInstaller? forPlatform() {
    if (kIsWeb) return null;
    if (Platform.isAndroid) return AndroidUpdateInstaller();
    if (Platform.isMacOS && !isSandboxed) return MacUpdateInstaller();
    return null;
  }

  static bool get isSandboxed =>
      Platform.environment.containsKey('APP_SANDBOX_CONTAINER_ID');
}

/// Opens the system package installer. Android itself asks for the "install
/// unknown apps" permission and refuses APKs signed with a different key.
class AndroidUpdateInstaller implements UpdateInstaller {
  static const _channel = MethodChannel('musicplayer/updater');

  @override
  Future<void> install(File package, String version) async {
    try {
      await _channel.invokeMethod<void>('install', {'path': package.path});
    } on PlatformException catch (e) {
      throw UpdateException(
          'Could not open the Android installer: ${e.message ?? e.code}');
    }
  }
}

/// Swaps the running .app bundle for the one inside the DMG, then relaunches.
class MacUpdateInstaller implements UpdateInstaller {
  static const _appName = 'musicplayer.app';

  final String bundlePath;
  final Future<ProcessResult> Function(String, List<String>) _run;
  final Future<void> Function(String bundle, String oldBundle) _relaunch;

  MacUpdateInstaller({
    String? bundlePath,
    Future<ProcessResult> Function(String, List<String>)? run,
    Future<void> Function(String bundle, String oldBundle)? relaunch,
  })  : bundlePath = bundlePath ??
            // <bundle>/Contents/MacOS/<executable>
            File(Platform.resolvedExecutable).parent.parent.parent.path,
        _run = run ?? Process.run,
        _relaunch = relaunch ?? _quitAndRelaunch;

  @override
  Future<void> install(File package, String version) async {
    if (!bundlePath.endsWith('.app') ||
        bundlePath.startsWith('/Volumes/') ||
        bundlePath.contains('/AppTranslocation/')) {
      throw const UpdateException(
          'Move the app to the Applications folder, open it from there, '
          'and try again.');
    }
    final parent = Directory(bundlePath).parent.path;
    // Staged next to the installed app so the final swap is a plain rename.
    final staged = Directory('$parent/.musicplayer-update-$pid.app');
    final old = Directory('$parent/.musicplayer-old-$pid.app');
    final mount = await package.parent.createTemp('mount');
    try {
      await _exec('/usr/bin/hdiutil', [
        'attach', package.path, //
        '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', mount.path,
      ]);
      try {
        await _exec('/usr/bin/ditto', ['${mount.path}/$_appName', staged.path]);
      } finally {
        await _run('/usr/bin/hdiutil', ['detach', mount.path, '-force']);
      }
      await _exec(
          '/usr/bin/codesign', ['--verify', '--deep', '--strict', staged.path]);

      final bundle = Directory(bundlePath);
      await bundle.rename(old.path);
      try {
        await staged.rename(bundlePath);
      } catch (_) {
        await old.rename(bundlePath);
        rethrow;
      }
    } on FileSystemException catch (e) {
      throw UpdateException(
          'macOS did not allow replacing the app in $parent. Allow it in '
          'System Settings › Privacy & Security › App Management, or install '
          'the DMG by hand. (${e.osError?.message ?? e.message})');
    } finally {
      try {
        if (staged.existsSync()) staged.deleteSync(recursive: true);
        // Not recursive: if detaching failed this is still a mounted volume.
        mount.deleteSync();
      } catch (_) {}
    }
    await _relaunch(bundlePath, old.path);
  }

  Future<void> _exec(String command, List<String> args) async {
    final result = await _run(command, args);
    if (result.exitCode != 0) {
      final detail = '${result.stderr}'.trim();
      throw UpdateException('Could not install the update '
          '(${command.split('/').last}: '
          '${detail.isEmpty ? 'exit ${result.exitCode}' : detail})');
    }
  }

  static Future<void> _quitAndRelaunch(String bundle, String oldBundle) async {
    // Outlives this process: opens the new version once the old one is gone.
    await Process.start(
      '/bin/sh',
      [
        '-c',
        r'while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; '
            r'open "$2"; rm -rf "$3"',
        'sh', '$pid', bundle, oldBundle, //
      ],
      mode: ProcessStartMode.detached,
    );
    try {
      await WidgetsBinding.instance
          .exitApplication(AppExitType.required)
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
    exit(0);
  }
}
