import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lyrics.dart';
import '../models/models.dart';

// Formats each platform can decode natively. Sent to the server so it only
// transcodes what this client can't play. Anything not listed → server sends
// transcoded AAC.
Set<String> _clientCanPlay() {
  if (kIsWeb) {
    // Most browsers: mp3, wav, m4a/aac, ogg. FLAC support is spotty in Safari.
    return {'mp3', 'wav', 'm4a', 'ogg'};
  }
  switch (defaultTargetPlatform) {
    case TargetPlatform.macOS:
      return {'mp3', 'wav', 'm4a', 'flac'};
    case TargetPlatform.iOS:
      return {'mp3', 'wav', 'm4a', 'flac'};
    case TargetPlatform.android:
      // Android supports all of these via ExoPlayer.
      return {'mp3', 'wav', 'm4a', 'ogg', 'flac'};
    default:
      return {'mp3', 'wav', 'm4a'};
  }
}

class ApiClient extends ChangeNotifier {
  static const _storage = FlutterSecureStorage();
  String? _baseUrl;
  String? _token;
  Map<String, dynamic> _sessionClaims = const {};

  String? get baseUrl => _baseUrl;
  String? get token => _token;
  bool get isLoggedIn => _token != null && _baseUrl != null;
  String? get accountKey {
    final id = _sessionClaims['sub'];
    return isLoggedIn && id is int ? jsonEncode([_baseUrl, id]) : null;
  }

  // Older single-account servers do not include the role in their tokens.
  bool get mayEditLyrics => _sessionClaims['isAdmin'] != false;

  void _setSessionToken(String? value) {
    _token = value;
    _sessionClaims = const {};
    // Claims are used only to partition local state and show app controls.
    final parts = value?.split('.');
    if (parts?.length != 3) return;
    try {
      _sessionClaims = jsonDecode(
              utf8.decode(base64Url.decode(base64Url.normalize(parts![1]))))
          as Map<String, dynamic>;
    } catch (_) {}
  }

  Future<String?> _read(String key) async {
    try {
      final v = await _storage.read(key: key);
      if (v != null) return v;
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('auth_$key');
    } catch (_) {}
    return null;
  }

  Future<void> _write(String key, String? value) async {
    try {
      if (value == null) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: value);
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value == null) {
        await prefs.remove('auth_$key');
      } else {
        await prefs.setString('auth_$key', value);
      }
    } catch (_) {}
  }

  Future<void> loadSession() async {
    _baseUrl = await _read('baseUrl');
    _setSessionToken(await _read('token'));
    notifyListeners();
  }

  Future<void> login(String baseUrl, String username, String password) async {
    final normalized = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final res = await http.post(
      Uri.parse('$normalized/api/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'username': username, 'password': password}),
    );
    if (res.statusCode != 200) {
      throw Exception('Login failed (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    _baseUrl = normalized;
    _setSessionToken(data['token'] as String);
    await _write('baseUrl', _baseUrl);
    await _write('token', _token);
    notifyListeners();
  }

  Future<void> logout() async {
    _setSessionToken(null);
    await _write('token', null);
    notifyListeners();
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  Future<dynamic> _get(String path) async {
    final session = _token;
    final res = await http.get(Uri.parse('$_baseUrl$path'), headers: _headers);
    if (res.statusCode == 401) {
      if (_token == session) await logout();
      throw Exception('Session expired');
    }
    if (res.statusCode != 200)
      throw Exception('GET $path -> ${res.statusCode}');
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<LyricsData> lyrics(int trackId) async {
    final data =
        await _get('/api/tracks/$trackId/lyrics') as Map<String, dynamic>;
    return (
      synced: data['synced'] as String?,
      plain: data['plain'] as String?,
      lyricsfile: data['lyricsfile'] as String?,
      source: LyricsSource.fromJson(data['source']),
      disabled: data['disabled'] == true,
    );
  }

  Future<List<LyricMatch>> searchLyrics(String query) async {
    final results =
        await _get('/api/lyrics/search?q=${Uri.encodeQueryComponent(query)}')
            as List;
    return results
        .map((item) => LyricMatch.fromJson(item as Map<String, dynamic>))
        .toList();
  }

  Future<LyricsData> saveLyrics(
    int trackId, {
    String? lrc,
    int? lrclibId,
  }) async {
    final data = await _send(
      'PUT',
      '/api/tracks/$trackId/lyrics',
      {if (lrc != null) 'lrc': lrc, if (lrclibId != null) 'lrclibId': lrclibId},
    ) as Map<String, dynamic>;
    return (
      synced: data['synced'] as String?,
      plain: data['plain'] as String?,
      lyricsfile: data['lyricsfile'] as String?,
      source: LyricsSource.fromJson(data['source']),
      disabled: false,
    );
  }

  Future<void> deleteLyrics(int trackId) async {
    await _send('DELETE', '/api/tracks/$trackId/lyrics');
  }

  Future<void> restoreAutomaticLyrics(int trackId) async {
    await _send('POST', '/api/tracks/$trackId/lyrics/restore');
  }

  Future<Map<LyricLine, LyricAnnotation>> annotateLyrics(
    List<LyricLine> lines, {
    String pronunciation = 'none',
    String translation = '',
    bool estimate = false,
  }) async {
    final annotated = <LyricLine, LyricAnnotation>{};
    for (var first = 0; first < lines.length; first += 256) {
      final batch = lines.skip(first).take(256).toList();
      final response = await _send('POST', '/api/lyrics/annotations', {
        'pronunciation': pronunciation,
        'translation': translation,
        'lines': [
          for (var i = 0; i < batch.length; i++)
            {
              'text': batch[i].text.length <= 1000 ? batch[i].text : '',
              if (estimate &&
                  batch[i].segments.isEmpty &&
                  batch[i].position != null)
                ...{
                  'startTime': batch[i].position!.inMilliseconds,
                  'endTime': batch[i].endMs ??
                      (first + i + 1 < lines.length
                          ? lines[first + i + 1].position?.inMilliseconds
                          : null),
                }..removeWhere((_, value) => value == null),
            },
        ],
      }).timeout(const Duration(seconds: 15)) as List;
      if (response.length != batch.length) continue;
      for (var i = 0; i < batch.length; i++) {
        annotated[batch[i]] = LyricAnnotation.fromJson(
            response[i] as Map<String, dynamic>, batch[i].text);
      }
    }
    return annotated;
  }

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, Uri.parse('$_baseUrl$path'))
      ..headers.addAll(_headers);
    if (body != null) req.body = jsonEncode(body);
    final streamed = await req.send();
    final res = await http.Response.fromStream(streamed);
    if (res.statusCode >= 400)
      throw Exception('$method $path -> ${res.statusCode}');
    return res.bodyBytes.isEmpty
        ? null
        : jsonDecode(utf8.decode(res.bodyBytes));
  }

  // --- Library ---
  Future<List<Album>> albums() async => (await _get('/api/albums') as List)
      .map((e) => Album.fromJson(e))
      .toList();

  Future<List<Track>> albumTracks(int albumId) async {
    final data = await _get('/api/albums/$albumId') as Map<String, dynamic>;
    return (data['tracks'] as List).map((e) => Track.fromJson(e)).toList();
  }

  Future<List<Track>> searchTracks(String q) async =>
      (await _get('/api/tracks?q=${Uri.encodeQueryComponent(q)}') as List)
          .map((e) => Track.fromJson(e))
          .toList();

  Future<Track> track(int id) async =>
      Track.fromJson(await _get('/api/tracks/$id') as Map<String, dynamic>);

  // --- Playlists ---
  Future<List<Playlist>> playlists() async =>
      (await _get('/api/playlists') as List)
          .map((e) => Playlist.fromJson(e))
          .toList();

  Future<List<Track>> playlistTracks(int id) async {
    final data = await _get('/api/playlists/$id') as Map<String, dynamic>;
    return (data['tracks'] as List).map((e) => Track.fromJson(e)).toList();
  }

  Future<Playlist> createPlaylist(String name) async =>
      Playlist.fromJson(await _send('POST', '/api/playlists', {'name': name}));

  Future<void> deletePlaylist(int id) => _send('DELETE', '/api/playlists/$id');

  Future<void> addToPlaylist(int playlistId, int trackId) =>
      _send('POST', '/api/playlists/$playlistId/tracks', {'trackId': trackId});

  Future<void> reorderPlaylist(int playlistId, List<int> trackIds) =>
      _send('PUT', '/api/playlists/$playlistId/tracks', {'trackIds': trackIds});

  // --- Prewarm ---
  // Ask the server to transcode-and-cache these tracks ahead of playback so the
  // first play is instant. Fire-and-forget: failures are ignored (playback
  // still works via on-demand transcode).
  Future<void> prewarm(List<int> ids) async {
    if (ids.isEmpty || !isLoggedIn) return;
    try {
      await _send('POST', '/api/prewarm', {'ids': ids});
    } catch (_) {
      /* best-effort */
    }
  }

  // --- Favorites ---
  Future<List<int>> favoriteIds() async =>
      (await _get('/api/favorites/ids') as List).cast<int>();

  Future<List<Track>> favoriteTracks() async =>
      (await _get('/api/favorites') as List)
          .map((e) => Track.fromJson(e))
          .toList();

  Future<void> addFavorite(int trackId) =>
      _send('POST', '/api/favorites/$trackId');

  Future<void> removeFavorite(int trackId) =>
      _send('DELETE', '/api/favorites/$trackId');

  // --- Listening stats ---
  Future<void> postListens(List<Map<String, dynamic>> events) =>
      _send('POST', '/api/stats/listens', {'events': events});

  static String _rangeQuery(DateTime? from, DateTime? to) {
    final q = [
      if (from != null) 'from=${formatDay(from)}',
      if (to != null) 'to=${formatDay(to)}',
    ];
    return q.isEmpty ? '' : '?${q.join('&')}';
  }

  Future<List<ListenDay>> listenCalendar(DateTime from, DateTime to) async {
    final res = await _get('/api/stats/calendar${_rangeQuery(from, to)}');
    return ((res as Map)['days'] as List)
        .map((e) => ListenDay.fromJson((e as Map).cast()))
        .toList();
  }

  Future<DayListenDetail> listenDay(DateTime day) async =>
      DayListenDetail.fromJson(
          (await _get('/api/stats/day/${formatDay(day)}') as Map).cast());

  // Most played in [from]..[to] (both inclusive); all time when null.
  Future<TopListens> topListens(
      {DateTime? from, DateTime? to, int limit = 10}) async {
    final range = _rangeQuery(from, to);
    final sep = range.isEmpty ? '?' : '&';
    return TopListens.fromJson(
        (await _get('/api/stats/top$range${sep}limit=$limit') as Map).cast());
  }

  // --- Media URLs ---
  // Optional [size] requests a square WebP thumbnail (smaller transfer for
  // list/search views); omit for the full-resolution cover.
  String coverUrl(int? coverArtId, {int? size}) {
    if (coverArtId == null) return '';
    final sizeParam = size != null ? '&size=$size' : '';
    return '$_baseUrl/api/cover/$coverArtId?token=$_token$sizeParam';
  }

  // When true, advertise only already-lossy formats so the server transcodes
  // lossless sources (flac/wav/ogg) to AAC — a user setting to trade quality for
  // smaller, smoother, cached, seekable playback. Kept in sync by PlayerService.
  bool preferAac = false;

  // Stream URL includes token (query) so native players can authenticate,
  // and canPlay so the server knows whether to transcode.
  Uri streamUri(int trackId) {
    final formats = preferAac ? const {'mp3', 'm4a'} : _clientCanPlay();
    final canPlay = formats.join(',');
    return Uri.parse(
        '$_baseUrl/api/stream/$trackId?token=$_token&canPlay=$canPlay');
  }
}
