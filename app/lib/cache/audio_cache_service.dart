import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../api/api_client.dart';
import '../models/models.dart';
import '../settings/settings_service.dart';

/// Where a track stands as an offline download.
enum DownloadState {
  /// Not marked for offline use.
  none,

  /// Marked, waiting for a download slot.
  queued,

  /// Being fetched right now (see [AudioCacheService.progressOf]).
  downloading,

  /// Marked and the file is on disk.
  done,

  /// Marked, but the last attempt failed (see [AudioCacheService.errorFor]).
  failed,
}

class _Cancelled implements Exception {
  const _Cancelled();
}

// On-disk audio cache plus the offline download manager.
//
// Files live in <app support>/audio_cache as `<trackId>.<ext>`. The extension
// is the real container (mp3/flac/m4a/aac/ogg/wav), not a generic one: iOS
// and macOS pick the decoder for a local file from its extension, so the old
// `<id>.audio` name made downloaded tracks unplayable there.
//
// Tracks the user downloaded are "offline": never auto-evicted, listed on the
// Downloads screen (their metadata is stored here so that list works with no
// network), and re-fetched on the next launch if the file is missing.
class AudioCacheService extends ChangeNotifier {
  final ApiClient api;
  final SettingsService settings;
  Directory? _cacheDir;
  bool _ready = false;

  // trackId → play count (persisted in _metaFile)
  final Map<int, int> _playCounts = {};
  // trackId → last access timestamp (ms)
  final Map<int, int> _lastAccess = {};
  // trackId → cached file, and its size in bytes
  final Map<int, File> _files = {};
  final Map<int, int> _fileSizes = {};
  // Tracks marked for offline use, in the order they were added.
  final LinkedHashSet<int> _offline = LinkedHashSet();
  // Metadata of offline tracks (so Downloads can be listed without the API).
  final Map<int, Track> _tracks = {};

  // --- download queue ---
  static const _maxParallel = 2;
  final LinkedHashSet<int> _pending = LinkedHashSet();
  // Active downloads → fraction done (null while the size is unknown).
  final Map<int, double?> _progress = {};
  final Map<int, String> _errors = {};
  final Map<int, List<Completer<DownloadState>>> _waiters = {};
  int _active = 0;

  AudioCacheService(this.api, this.settings);

  bool get ready => _ready;

  /// Whether this platform can keep audio files (false on web, or when the
  /// cache directory could not be created).
  bool get supported => !kIsWeb && _cacheDir != null;

  bool isCached(int trackId) => _files.containsKey(trackId);
  int getPlayCount(int trackId) => _playCounts[trackId] ?? 0;

  int get cacheSizeBytes => _fileSizes.values.fold(0, (a, b) => a + b);
  double get cacheSizeMB => cacheSizeBytes / (1024 * 1024);

  DownloadState stateOf(int trackId) {
    if (!_offline.contains(trackId)) return DownloadState.none;
    if (_progress.containsKey(trackId)) return DownloadState.downloading;
    if (_pending.contains(trackId)) return DownloadState.queued;
    if (_files.containsKey(trackId)) return DownloadState.done;
    return DownloadState.failed;
  }

  /// True once the track is marked offline AND its file is on disk.
  bool isDownloaded(int trackId) => stateOf(trackId) == DownloadState.done;

  /// Fraction (0–1) of an active download, null when unknown or not active.
  double? progressOf(int trackId) => _progress[trackId];

  /// Short reason the last download attempt failed, if it did.
  String? errorFor(int trackId) => _errors[trackId];

  /// Every track marked for offline use (whatever its state), oldest first.
  List<Track> get downloadedTracks => [
        for (final id in _offline)
          if (_tracks[id] != null) _tracks[id]!,
      ];

  int get offlineCount => _offline.length;

  File get _metaFile => File('${_cacheDir!.path}/_meta.json');

  /// [directory] overrides the cache location (tests).
  Future<void> init({Directory? directory}) async {
    if (kIsWeb) {
      _ready = true;
      return;
    }
    try {
      final dir = directory ??
          Directory(
              '${(await getApplicationSupportDirectory()).path}/audio_cache');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      _cacheDir = dir;
      await _loadMeta();
    } catch (e) {
      debugPrint('Audio cache unavailable: $e');
    }
    _ready = true;
    notifyListeners();
  }

  Future<void> _loadMeta() async {
    try {
      if (_metaFile.existsSync()) {
        final j =
            jsonDecode(await _metaFile.readAsString()) as Map<String, dynamic>;
        final counts = j['playCounts'] as Map<String, dynamic>? ?? {};
        final access = j['lastAccess'] as Map<String, dynamic>? ?? {};
        final offline = j['offline'] as List? ?? [];
        final tracks = j['tracks'] as List? ?? [];
        for (final e in counts.entries) {
          _playCounts[int.parse(e.key)] = e.value as int;
        }
        for (final e in access.entries) {
          _lastAccess[int.parse(e.key)] = e.value as int;
        }
        for (final id in offline) {
          _offline.add(id as int);
        }
        for (final t in tracks) {
          final track = Track.fromJson((t as Map).cast<String, dynamic>());
          if (_offline.contains(track.id)) _tracks[track.id] = track;
        }
      }
    } catch (e) {
      debugPrint('Audio cache metadata unreadable: $e');
    }
    _scanDisk();
  }

  // Rebuild the file index from disk. Also drops partial downloads left by a
  // killed app and gives legacy `<id>.audio` files their real extension.
  void _scanDisk() {
    _files.clear();
    _fileSizes.clear();
    final dir = _cacheDir;
    if (dir == null || !dir.existsSync()) return;
    final pattern = RegExp(r'^(\d+)\.([a-z0-9]+)$');
    for (final entry in dir.listSync()) {
      if (entry is! File) continue;
      final match = pattern.firstMatch(entry.uri.pathSegments.last);
      if (match == null) continue;
      final id = int.parse(match.group(1)!);
      final ext = match.group(2)!;
      var file = entry;
      try {
        if (ext == 'part') {
          file.deleteSync();
          continue;
        }
        if (ext == 'audio') {
          final real = sniffExtension(_readHead(file));
          if (real != null) file = file.renameSync('${dir.path}/$id.$real');
        }
        _files[id] = file;
        _fileSizes[id] = file.lengthSync();
      } catch (_) {}
    }
  }

  static List<int> _readHead(File file) {
    final raf = file.openSync();
    try {
      return raf.readSync(12);
    } finally {
      raf.closeSync();
    }
  }

  // Writes are chained and atomic (temp file + rename) so two downloads
  // finishing together, or the app dying mid-write, can't corrupt the file.
  Future<void> _saving = Future.value();
  Future<void> _saveMeta() {
    final dir = _cacheDir;
    if (dir == null) return Future.value();
    return _saving = _saving.then((_) async {
      try {
        final tmp = File('${dir.path}/_meta.json.tmp');
        await tmp.writeAsString(
          jsonEncode({
            'playCounts': _playCounts.map((k, v) => MapEntry(k.toString(), v)),
            'lastAccess': _lastAccess.map((k, v) => MapEntry(k.toString(), v)),
            'offline': _offline.toList(),
            'tracks': [
              for (final id in _offline)
                if (_tracks[id] != null) _tracks[id]!.toJson(),
            ],
          }),
          flush: true,
        );
        await tmp.rename(_metaFile.path);
      } catch (e) {
        debugPrint('Audio cache metadata not saved: $e');
      }
    });
  }

  void recordPlay(int trackId) {
    _playCounts[trackId] = (_playCounts[trackId] ?? 0) + 1;
    _lastAccess[trackId] = DateTime.now().millisecondsSinceEpoch;
    _saveMeta();
  }

  /// Local file URI for a cached track, or null if it isn't on disk.
  Uri? localUri(int trackId) {
    final file = _files[trackId];
    if (file == null) return null;
    if (!file.existsSync()) {
      _files.remove(trackId);
      _fileSizes.remove(trackId);
      return null;
    }
    _lastAccess[trackId] = DateTime.now().millisecondsSinceEpoch;
    return file.uri;
  }

  /// Mark [track] for offline use and download it. Completes when the track
  /// settles: [DownloadState.done], [DownloadState.failed], or
  /// [DownloadState.none] if the download was cancelled meanwhile.
  Future<DownloadState> download(Track track) {
    if (!supported) return Future.value(DownloadState.failed);
    final id = track.id;
    _tracks[id] = track;
    _offline.add(id);
    _errors.remove(id);
    if (_files.containsKey(id)) {
      // Already in the cache: just pin it.
      _saveMeta();
      notifyListeners();
      return Future.value(DownloadState.done);
    }
    final done = Completer<DownloadState>();
    (_waiters[id] ??= []).add(done);
    if (!_progress.containsKey(id)) _pending.add(id);
    _saveMeta();
    notifyListeners();
    _pump();
    return done.future;
  }

  /// Download several tracks (an album). Returns how many failed.
  Future<int> downloadAll(Iterable<Track> tracks) async {
    final results = await Future.wait(tracks.map(download));
    return results.where((s) => s == DownloadState.failed).length;
  }

  /// Restart downloads that never finished (app killed mid-download, earlier
  /// failure) and fill in metadata missing from older installs. Call once
  /// logged in.
  void resume() {
    if (!supported) return;
    var queued = false;
    for (final id in _offline) {
      if (_files.containsKey(id) || _progress.containsKey(id)) continue;
      queued = _pending.add(id) || queued;
    }
    if (queued) {
      notifyListeners();
      _pump();
    }
    _resolveMissingTracks();
  }

  // Installs from before the Downloads list only stored track ids.
  Future<void> _resolveMissingTracks() async {
    final missing = _offline.where((id) => !_tracks.containsKey(id)).toList();
    if (missing.isEmpty) return;
    for (final id in missing) {
      try {
        final track = await api.track(id);
        if (_offline.contains(id)) _tracks[id] = track;
      } catch (_) {}
    }
    await _saveMeta();
    notifyListeners();
  }

  /// Unmark a track (cancelling its download if still running). The file stays
  /// as ordinary cache and is evicted when space is needed.
  Future<void> removeOffline(int trackId) => removeAllOffline([trackId]);

  Future<void> removeAllOffline(Iterable<int> trackIds) async {
    for (final id in trackIds) {
      _offline.remove(id);
      _tracks.remove(id);
      _errors.remove(id);
      // An active download notices it is no longer wanted and stops itself;
      // _run then settles its waiters.
      if (_pending.remove(id)) _settle(id, DownloadState.none);
    }
    notifyListeners();
    await _saveMeta();
    await _evictIfNeeded();
  }

  void _settle(int id, DownloadState state) {
    for (final c in _waiters.remove(id) ?? const <Completer<DownloadState>>[]) {
      c.complete(state);
    }
  }

  void _pump() {
    while (_active < _maxParallel && _pending.isNotEmpty) {
      final id = _pending.first;
      _pending.remove(id);
      _active++;
      _progress[id] = null;
      notifyListeners();
      _run(id);
    }
  }

  Future<void> _run(int id) async {
    var result = DownloadState.none;
    try {
      await _fetch(id);
      result = DownloadState.done;
    } on _Cancelled {
      // removed while downloading
    } catch (e) {
      if (_offline.contains(id)) {
        result = DownloadState.failed;
        _errors[id] = _describe(e);
      }
      debugPrint('Download of track $id failed: ${_describe(e)}');
    }
    _active--;
    _progress.remove(id);
    // Removed and re-added while the old fetch was winding down: go again.
    final retry = result == DownloadState.none && _offline.contains(id);
    if (retry) _pending.add(id);
    notifyListeners();
    _pump();
    // Callers hear "done" only once it is on record.
    await _saveMeta();
    if (!retry) _settle(id, result);
    if (result == DownloadState.done) await _evictIfNeeded();
  }

  // Stream the track to `<id>.part`, then rename it into place — a file under
  // its final name is always complete.
  Future<void> _fetch(int id) async {
    final dir = _cacheDir!;
    final part = File('${dir.path}/$id.part');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    RandomAccessFile? out;
    try {
      final request = await client.getUrl(api.streamUri(id));
      // The server may have to transcode before it answers.
      final response =
          await request.close().timeout(const Duration(minutes: 3));
      if (response.statusCode != 200) {
        throw HttpException('server answered ${response.statusCode}');
      }
      final total = response.contentLength; // -1 when unknown
      final head = <int>[];
      var received = 0;
      var shown = 0.0;
      out = await part.open(mode: FileMode.write);
      await for (final chunk in response.timeout(const Duration(seconds: 60))) {
        if (!_offline.contains(id)) throw const _Cancelled();
        if (head.length < 12) {
          head.addAll(chunk.take(math.min(chunk.length, 12 - head.length)));
        }
        await out.writeFrom(chunk);
        received += chunk.length;
        if (total > 0 && received / total - shown >= 0.02) {
          shown = received / total;
          _progress[id] = shown;
          notifyListeners();
        }
      }
      await out.close();
      out = null;
      if (!_offline.contains(id)) throw const _Cancelled();
      if (received == 0 || (total > 0 && received != total)) {
        throw const HttpException('download was cut short');
      }
      final ext = _extensionFor(head, response.headers.contentType?.mimeType);
      final dest = await part.rename('${dir.path}/$id.$ext');
      _files[id] = dest;
      _fileSizes[id] = received;
      _lastAccess[id] = DateTime.now().millisecondsSinceEpoch;
    } finally {
      client.close(force: true);
      try {
        await out?.close();
      } catch (_) {}
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {}
    }
  }

  // Never includes the request URL: it carries the session token.
  static String _describe(Object e) {
    if (e is HttpException) return e.message;
    if (e is TimeoutException) return 'timed out';
    if (e is SocketException || e is TlsException) return 'no connection';
    if (e is FileSystemException) return 'could not write the file';
    return 'unexpected error';
  }

  static const _mimeExtensions = {
    'audio/mpeg': 'mp3',
    'audio/mp3': 'mp3',
    'audio/flac': 'flac',
    'audio/x-flac': 'flac',
    'audio/mp4': 'm4a',
    'audio/x-m4a': 'm4a',
    'audio/aac': 'aac',
    'audio/ogg': 'ogg',
    'audio/wav': 'wav',
    'audio/x-wav': 'wav',
  };

  static bool _startsWith(List<int> bytes, int offset, String magic) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// File extension for audio data starting with [head], or null if the
  /// container isn't recognised.
  @visibleForTesting
  static String? sniffExtension(List<int> head) {
    if (_startsWith(head, 0, 'fLaC')) return 'flac';
    if (_startsWith(head, 0, 'OggS')) return 'ogg';
    if (_startsWith(head, 0, 'RIFF')) return 'wav';
    if (_startsWith(head, 4, 'ftyp')) return 'm4a';
    if (head.length >= 2 && head[0] == 0xFF) {
      if ((head[1] & 0xF6) == 0xF0) return 'aac'; // ADTS sync word
      if ((head[1] & 0xE0) == 0xE0) return 'mp3'; // MPEG audio frame sync
    }
    if (_startsWith(head, 0, 'ID3')) return 'mp3';
    return null;
  }

  static String _extensionFor(List<int> head, String? mime) {
    final sniffed = sniffExtension(head);
    // An ID3 tag usually means MP3 but can prefix other formats, so there the
    // server's Content-Type wins; real container magic always wins.
    if (sniffed != null && !_startsWith(head, 0, 'ID3')) return sniffed;
    return _mimeExtensions[mime] ?? sniffed ?? 'audio';
  }

  Future<void> _evictIfNeeded() async {
    final maxBytes = settings.maxCacheMB * 1024 * 1024;
    if (cacheSizeBytes <= maxBytes) return;

    // Build eviction candidates: cached but NOT offline
    final candidates =
        _files.keys.where((id) => !_offline.contains(id)).toList();

    // Sort by score: lower play count + older access → evict first
    candidates.sort((a, b) {
      final scoreA =
          (_playCounts[a] ?? 0) * 1000 + (_lastAccess[a] ?? 0) ~/ 1000000;
      final scoreB =
          (_playCounts[b] ?? 0) * 1000 + (_lastAccess[b] ?? 0) ~/ 1000000;
      return scoreA.compareTo(scoreB);
    });

    for (final id in candidates) {
      if (cacheSizeBytes <= maxBytes) break;
      await _deleteFile(id);
    }
    notifyListeners();
  }

  Future<void> _deleteFile(int id) async {
    final file = _files.remove(id);
    _fileSizes.remove(id);
    try {
      if (file != null && file.existsSync()) await file.delete();
    } catch (_) {}
  }

  Future<void> clearCache() async {
    if (!supported) return;
    // Unmark first so running downloads stop instead of re-creating files.
    final queued = _pending.toList();
    _offline.clear();
    _tracks.clear();
    _errors.clear();
    _pending.clear();
    for (final id in queued) {
      _settle(id, DownloadState.none);
    }
    for (final id in _files.keys.toList()) {
      await _deleteFile(id);
    }
    _playCounts.clear();
    _lastAccess.clear();
    await _saveMeta();
    notifyListeners();
  }
}
