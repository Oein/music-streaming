import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../settings/settings_service.dart';
import 'page_reload.dart';
import 'update_installer.dart';

/// What pressing "update" can do on this device.
enum UpdateMethod {
  /// Download, verify and install from inside the app (Android, macOS).
  install,

  /// Open the release page; the OS doesn't let the app install itself (iOS).
  openPage,

  /// Reload the tab to get the build the server already has (web).
  reload,
}

enum UpdateStatus { idle, checking, downloading, installing }

class AppUpdate {
  final String version;
  final Uri page;
  final String notes;

  /// The package to install; null on web.
  final Uri? package;
  final String? sha256;
  final int size;

  const AppUpdate({
    required this.version,
    required this.page,
    this.notes = '',
    this.package,
    this.sha256,
    this.size = 0,
  });
}

/// Finds newer releases and installs them.
///
/// Native builds follow the project's GitHub releases; a release only counts
/// once it carries this platform's package, because the APK is attached a
/// little after the Apple builds. The web app compares itself with the
/// `version.json` deployed next to it.
class UpdateService extends ChangeNotifier {
  static const _repo = 'Oein/music-streaming';
  static const _checkEvery = Duration(hours: 6);

  final SettingsService _settings;
  final http.Client _http;
  final UpdateInstaller? _installer;
  final Future<Directory> Function() _tempDir;
  final TargetPlatform _platform;
  final bool _web;

  UpdateService(
    this._settings, {
    String? currentVersion,
    http.Client? client,
    UpdateInstaller? installer,
    Future<Directory> Function()? tempDir,
    TargetPlatform? platform,
    bool web = kIsWeb,
  })  : _currentVersion = currentVersion,
        _http = client ?? http.Client(),
        _installer = installer ?? UpdateInstaller.forPlatform(),
        _tempDir = tempDir ?? getTemporaryDirectory,
        _platform = platform ?? defaultTargetPlatform,
        _web = web;

  Timer? _timer;
  bool _cancelled = false;

  String? _currentVersion;
  String? get currentVersion => _currentVersion;

  UpdateStatus _status = UpdateStatus.idle;
  UpdateStatus get status => _status;
  bool get busy => _status != UpdateStatus.idle;

  AppUpdate? _available;
  AppUpdate? get available => _available;

  /// Fraction (0–1) of the running download.
  double _progress = 0;
  double get progress => _progress;

  /// Why the last user-requested check or install failed.
  String? _error;
  String? get error => _error;

  /// Whether a check has completed since launch.
  bool _checked = false;
  bool get checked => _checked;

  UpdateMethod get method => _web
      ? UpdateMethod.reload
      : _installer != null
          ? UpdateMethod.install
          : UpdateMethod.openPage;

  /// Reads the running version and begins periodic checks.
  Future<void> start() async {
    try {
      _currentVersion ??= (await PackageInfo.fromPlatform()).version;
      notifyListeners();
    } catch (e) {
      debugPrint('App version unavailable: $e');
      return;
    }
    if (method == UpdateMethod.install) {
      // Packages from earlier updates are of no use any more.
      try {
        final dir = await _packageDir();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    }
    void autoCheck() {
      if (_settings.autoCheckUpdates) check(silent: true);
    }

    autoCheck();
    _timer = Timer.periodic(_checkEvery, (_) => autoCheck());
  }

  /// [silent] checks run in the background and don't report failures.
  Future<void> check({bool silent = false}) async {
    final current = _currentVersion;
    if (busy || current == null) return;
    _status = UpdateStatus.checking;
    _error = null;
    notifyListeners();
    try {
      final latest = await (_web ? _deployedWebBuild() : _latestRelease())
          .timeout(const Duration(seconds: 20));
      _available = latest != null && isNewerVersion(latest.version, current)
          ? latest
          : null;
      _checked = true;
    } catch (e) {
      debugPrint('Update check failed: $e');
      if (!silent) {
        _error = e is UpdateException
            ? e.message
            : 'Could not check for updates. Check your connection.';
      }
    }
    _status = UpdateStatus.idle;
    notifyListeners();
  }

  Future<AppUpdate?> _latestRelease() async {
    final asset = switch (_platform) {
      TargetPlatform.android => 'music.apk',
      TargetPlatform.macOS => 'MusicPlayer.dmg',
      TargetPlatform.iOS => 'MusicPlayer.ipa',
      _ => null,
    };
    if (asset == null) return null;
    final res = await _http.get(
      Uri.https('api.github.com', '/repos/$_repo/releases/latest'),
      headers: {'Accept': 'application/vnd.github+json'},
    );
    if (res.statusCode != 200) {
      throw UpdateException(
          'Could not check for updates (GitHub answered ${res.statusCode}).');
    }
    final release =
        jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    for (final a in (release['assets'] as List).cast<Map<String, dynamic>>()) {
      if (a['name'] != asset || a['state'] != 'uploaded') continue;
      final digest = a['digest'] as String?;
      return AppUpdate(
        version: (release['tag_name'] as String).replaceFirst('v', ''),
        page: Uri.parse(release['html_url'] as String),
        notes: _readableNotes(release['body'] as String? ?? ''),
        package: Uri.parse(a['browser_download_url'] as String),
        sha256: digest != null && digest.startsWith('sha256:')
            ? digest.substring(7)
            : null,
        size: a['size'] as int,
      );
    }
    return null;
  }

  // Notes are shown as plain text: drops heading and bold marks, and the
  // "Full Changelog" link that GitHub adds to generated notes.
  static String _readableNotes(String body) => body
      .split('\n')
      .where((line) => !line.contains('**Full Changelog**'))
      .map((line) =>
          line.replaceFirst(RegExp(r'^#+\s+'), '').replaceAll('**', ''))
      .join('\n')
      .trim();

  Future<AppUpdate?> _deployedWebBuild() async {
    final res = await _http.get(Uri.base
        .resolve('version.json?t=${DateTime.now().millisecondsSinceEpoch}'));
    if (res.statusCode != 200) {
      throw UpdateException(
          'Could not check for updates (server answered ${res.statusCode}).');
    }
    final version = (jsonDecode(res.body) as Map<String, dynamic>)['version'];
    return AppUpdate(version: version as String, page: Uri.base);
  }

  /// Applies [available] the way [method] describes.
  Future<void> apply() async {
    final update = _available;
    if (busy || update == null) return;
    _error = null;
    switch (method) {
      case UpdateMethod.reload:
        reloadPage();
      case UpdateMethod.openPage:
        await openPage();
      case UpdateMethod.install:
        await _downloadAndInstall(update);
    }
  }

  /// Opens the release in the browser: the way to update by hand.
  Future<void> openPage() async {
    final update = _available;
    if (update == null) return;
    try {
      if (await launchUrl(update.page, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {}
    _error = 'Could not open ${update.page}';
    notifyListeners();
  }

  void cancelDownload() {
    if (_status == UpdateStatus.downloading) _cancelled = true;
  }

  Future<void> _downloadAndInstall(AppUpdate update) async {
    _cancelled = false;
    _progress = 0;
    _status = UpdateStatus.downloading;
    notifyListeners();
    try {
      final package = await _download(update);
      if (package != null) {
        _status = UpdateStatus.installing;
        notifyListeners();
        await _installer!.install(package, update.version);
      }
    } on UpdateException catch (e) {
      _error = e.message;
    } catch (e) {
      debugPrint('Update failed: $e');
      _error = 'The update could not be downloaded. Try again.';
    }
    _status = UpdateStatus.idle;
    notifyListeners();
  }

  Future<Directory> _packageDir() async =>
      Directory('${(await _tempDir()).path}/updates');

  /// The verified package, or null if the user cancelled.
  Future<File?> _download(AppUpdate update) async {
    final expected = update.sha256;
    if (expected == null) {
      throw const UpdateException(
          'This release has no checksum, so it can\'t be installed safely.');
    }
    final dir = await _packageDir();
    dir.createSync(recursive: true);
    final file = File('${dir.path}/${update.package!.pathSegments.last}');
    // Still there when the user backed out of the installer and tries again.
    if (file.existsSync() &&
        '${await sha256.bind(file.openRead()).first}' == expected) {
      return file;
    }

    final response = await _http
        .send(http.Request('GET', update.package!))
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw UpdateException('Download failed (${response.statusCode}).');
    }
    final part = File('${file.path}.part');
    final sink = part.openWrite();
    var received = 0;
    var shown = 0;
    try {
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 30))) {
        if (_cancelled) break;
        sink.add(chunk);
        received += chunk.length;
        final percent =
            update.size > 0 ? (received * 100 ~/ update.size).clamp(0, 100) : 0;
        if (percent != shown) {
          shown = percent;
          _progress = percent / 100;
          // Keeps a fast connection from outrunning a slow disk.
          await sink.flush();
          notifyListeners();
        }
      }
    } finally {
      await sink.close();
    }
    if (_cancelled) {
      part.deleteSync();
      return null;
    }
    if ('${await sha256.bind(part.openRead()).first}' != expected) {
      part.deleteSync();
      throw const UpdateException(
          'The download was damaged. Nothing was installed; try again.');
    }
    return part.renameSync(file.path);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _http.close();
    super.dispose();
  }
}

/// Compares dotted versions; build metadata and suffixes are ignored.
bool isNewerVersion(String candidate, String current) {
  List<int> parts(String v) => [
        for (final p in v.split(RegExp(r'[+-]')).first.split('.'))
          int.tryParse(p) ?? 0,
      ];
  final a = parts(candidate), b = parts(current);
  for (var i = 0; i < a.length || i < b.length; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}
