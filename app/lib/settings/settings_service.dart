import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

// User-tunable playback/UI preferences, persisted locally.
//
// Stored in SharedPreferences: nothing here is secret, and the keychain-backed
// secure storage fails silently in unsigned builds (DMG/IPA), which made every
// setting reset on restart. Older installs that only have the secure-storage
// copy are read once and migrated.
class SettingsService extends ChangeNotifier {
  static const _legacyStorage = FlutterSecureStorage();
  static const _key = 'settings';
  static const _prefsKey = 'settings_v1';

  // How many upcoming tracks to buffer ahead (maps to player buffer sizing).
  int preloadCount = 2;
  // Max media buffer/cache to use, in megabytes.
  int maxCacheMB = 512;
  // Whether to show a loading/buffering indicator during playback.
  bool showLoadingIndicator = true;
  // Album browsing layout: grid (false) or list (true).
  bool albumListView = false;
  // Album sort key: 'name' | 'artist' | 'year' | 'added'.
  String albumSort = 'name';
  // App-internal playback volume (0.0–1.0), NOT the OS/system volume.
  double volume = 1.0;
  // Force server-side AAC transcoding instead of native lossless playback.
  // Trades audio quality for smaller/smoother (cached, seekable) streams.
  bool forceAac = false;
  bool showLyricsByDefault = true;
  double lyricsFontScale = 1;
  double lyricsLineSpacing = 1;
  int lyricsContextLines = -1;
  int lyricsFullscreenDelay = 0;
  bool estimateLyricTiming = false;
  bool showLyricFurigana = true;
  String lyricsPronunciation = 'none';
  String lyricsTranslation = '';
  bool autoCheckUpdates = true;

  final Map<String, int> _lyricsOffsets = {};

  String _lyricsOffsetKey(String? server, int trackId) =>
      jsonEncode([server, trackId]);

  int lyricsOffsetMs(String? server, int trackId) =>
      _lyricsOffsets[_lyricsOffsetKey(server, trackId)] ?? 0;

  Future<void> setLyricsOffsetMs(
      String? server, int trackId, int offsetMs) async {
    final key = _lyricsOffsetKey(server, trackId);
    if (offsetMs == 0) {
      _lyricsOffsets.remove(key);
    } else {
      _lyricsOffsets[key] = offsetMs;
    }
    await _save();
    notifyListeners();
  }

  Future<void> load() async {
    try {
      String? raw;
      try {
        raw = (await SharedPreferences.getInstance()).getString(_prefsKey);
      } catch (_) {}
      if (raw == null) {
        try {
          raw = await _legacyStorage.read(key: _key);
        } catch (_) {}
      }
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        preloadCount = (j['preloadCount'] as int?) ?? preloadCount;
        maxCacheMB = (j['maxCacheMB'] as int?) ?? maxCacheMB;
        showLoadingIndicator =
            (j['showLoadingIndicator'] as bool?) ?? showLoadingIndicator;
        albumListView = (j['albumListView'] as bool?) ?? albumListView;
        albumSort = (j['albumSort'] as String?) ?? albumSort;
        volume = (j['volume'] as num?)?.toDouble().clamp(0.0, 1.0) ?? volume;
        forceAac = (j['forceAac'] as bool?) ?? forceAac;
        showLyricsByDefault =
            (j['showLyricsByDefault'] as bool?) ?? showLyricsByDefault;
        lyricsFontScale =
            (j['lyricsFontScale'] as num?)?.toDouble().clamp(0.85, 1.2) ??
                lyricsFontScale;
        lyricsLineSpacing =
            (j['lyricsLineSpacing'] as num?)?.toDouble().clamp(0.5, 3.0) ??
                lyricsLineSpacing;
        lyricsContextLines =
            (j['lyricsContextLines'] as int?) ?? lyricsContextLines;
        lyricsFullscreenDelay =
            (j['lyricsFullscreenDelay'] as int?) ?? lyricsFullscreenDelay;
        estimateLyricTiming =
            (j['estimateLyricTiming'] as bool?) ?? estimateLyricTiming;
        final pronunciation = j['lyricsPronunciation'] as String?;
        showLyricFurigana =
            (j['showLyricFurigana'] as bool?) ?? (pronunciation != 'none');
        if (pronunciation != null && pronunciation != 'furigana') {
          lyricsPronunciation = pronunciation;
        }
        lyricsTranslation =
            (j['lyricsTranslation'] as String?) ?? lyricsTranslation;
        autoCheckUpdates = (j['autoCheckUpdates'] as bool?) ?? autoCheckUpdates;
        final offsets = j['lyricsOffsets'];
        if (offsets is Map<String, dynamic>) {
          for (final entry in offsets.entries) {
            if (entry.value case final int offset) {
              _lyricsOffsets[entry.key] = offset;
            }
          }
        }
      }
    } catch (_) {
      /* keep defaults */
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'preloadCount': preloadCount,
          'maxCacheMB': maxCacheMB,
          'showLoadingIndicator': showLoadingIndicator,
          'albumListView': albumListView,
          'albumSort': albumSort,
          'volume': volume,
          'forceAac': forceAac,
          'showLyricsByDefault': showLyricsByDefault,
          'lyricsFontScale': lyricsFontScale,
          'lyricsLineSpacing': lyricsLineSpacing,
          'lyricsContextLines': lyricsContextLines,
          'lyricsFullscreenDelay': lyricsFullscreenDelay,
          'estimateLyricTiming': estimateLyricTiming,
          'showLyricFurigana': showLyricFurigana,
          'lyricsPronunciation': lyricsPronunciation,
          'lyricsTranslation': lyricsTranslation,
          'autoCheckUpdates': autoCheckUpdates,
          'lyricsOffsets': _lyricsOffsets,
        }),
      );
    } catch (_) {
      /* non-persistent */
    }
  }

  // `playbackChanged` is true when a change affects the audio player's load
  // configuration (so the player must be reconfigured).
  Future<void> update({
    int? preloadCount,
    int? maxCacheMB,
    bool? showLoadingIndicator,
    bool? albumListView,
    String? albumSort,
    double? volume,
    bool? forceAac,
    bool? showLyricsByDefault,
    double? lyricsFontScale,
    double? lyricsLineSpacing,
    int? lyricsContextLines,
    int? lyricsFullscreenDelay,
    bool? estimateLyricTiming,
    bool? showLyricFurigana,
    String? lyricsPronunciation,
    String? lyricsTranslation,
    bool? autoCheckUpdates,
  }) async {
    var playbackChanged = false;
    var formatChanged = false;
    if (preloadCount != null && preloadCount != this.preloadCount) {
      this.preloadCount = preloadCount;
      playbackChanged = true;
    }
    if (maxCacheMB != null && maxCacheMB != this.maxCacheMB) {
      this.maxCacheMB = maxCacheMB;
      playbackChanged = true;
    }
    if (showLoadingIndicator != null) {
      this.showLoadingIndicator = showLoadingIndicator;
    }
    if (albumListView != null) this.albumListView = albumListView;
    if (albumSort != null) this.albumSort = albumSort;
    if (volume != null) this.volume = volume.clamp(0.0, 1.0);
    if (forceAac != null && forceAac != this.forceAac) {
      this.forceAac = forceAac;
      formatChanged = true;
    }
    this.showLyricsByDefault = showLyricsByDefault ?? this.showLyricsByDefault;
    this.lyricsFontScale =
        lyricsFontScale?.clamp(0.85, 1.2) ?? this.lyricsFontScale;
    this.lyricsLineSpacing =
        lyricsLineSpacing?.clamp(0.5, 3.0) ?? this.lyricsLineSpacing;
    this.lyricsContextLines = lyricsContextLines ?? this.lyricsContextLines;
    this.lyricsFullscreenDelay =
        lyricsFullscreenDelay ?? this.lyricsFullscreenDelay;
    this.estimateLyricTiming = estimateLyricTiming ?? this.estimateLyricTiming;
    this.showLyricFurigana = showLyricFurigana ?? this.showLyricFurigana;
    this.lyricsPronunciation = lyricsPronunciation ?? this.lyricsPronunciation;
    this.lyricsTranslation = lyricsTranslation ?? this.lyricsTranslation;
    this.autoCheckUpdates = autoCheckUpdates ?? this.autoCheckUpdates;
    await _save();
    notifyListeners();
    if (playbackChanged) _playbackConfigListeners.forEach((f) => f());
    if (formatChanged) _formatListeners.forEach((f) => f());
  }

  // PlayerService subscribes here to rebuild its player on load-config changes.
  final List<VoidCallback> _playbackConfigListeners = [];
  void onPlaybackConfigChanged(VoidCallback cb) =>
      _playbackConfigListeners.add(cb);

  // PlayerService subscribes here to reload the current track with the new
  // stream format (AAC vs native) when [forceAac] is toggled.
  final List<VoidCallback> _formatListeners = [];
  void onAudioFormatChanged(VoidCallback cb) => _formatListeners.add(cb);
}
