import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:musicplayer/api/api_client.dart';
import 'package:musicplayer/cache/audio_cache_service.dart';
import 'package:musicplayer/models/models.dart';
import 'package:musicplayer/settings/settings_service.dart';

// No TestWidgetsFlutterBinding here on purpose: it replaces HttpClient with a
// stub that answers 400, and these tests download from a real local server.

class _FakeApi extends ApiClient {
  final int port;
  _FakeApi(this.port);

  @override
  Uri streamUri(int trackId) =>
      Uri.parse('http://127.0.0.1:$port/api/stream/$trackId?token=secret');

  @override
  Future<Track> track(int id) async => _track(id);
}

Track _track(int id) =>
    Track(id: id, title: 'Song $id', artist: 'Artist', format: 'flac');

List<int> _flac(int size) => [...'fLaC'.codeUnits, ...List.filled(size - 4, 7)];

void main() {
  late HttpServer server;
  late Directory dir;
  late _FakeApi api;
  // trackId → handler; lets each test script the server.
  final handlers = <int, Future<void> Function(HttpResponse)>{};
  var requests = 0;

  Future<AudioCacheService> open() async {
    final cache = AudioCacheService(api, SettingsService());
    await cache.init(directory: dir);
    return cache;
  }

  void serve(int id, List<int> body, {String type = 'audio/flac'}) {
    handlers[id] = (res) async {
      res.headers.contentType = ContentType.parse(type);
      res.contentLength = body.length;
      res.add(body);
    };
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('audio_cache_test');
    handlers.clear();
    requests = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests++;
      final id = int.parse(req.uri.pathSegments.last);
      final handler = handlers[id];
      if (handler == null) {
        req.response.statusCode = 404;
      } else {
        await handler(req.response);
      }
      try {
        await req.response.close();
      } catch (_) {
        // the handler dropped the connection on purpose
      }
    });
    api = _FakeApi(server.port);
  });

  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  test('downloads a track to a file with its real extension', () async {
    final body = _flac(300 * 1024);
    serve(1, body);
    final cache = await open();
    expect(cache.stateOf(1), DownloadState.none);

    expect(await cache.download(_track(1)), DownloadState.done);

    expect(cache.isDownloaded(1), isTrue);
    final file = File.fromUri(cache.localUri(1)!);
    expect(file.path, endsWith('/1.flac'));
    expect(file.readAsBytesSync(), body);
    expect(cache.downloadedTracks.map((t) => t.title), ['Song 1']);
    expect(dir.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
  });

  test('names transcoded AAC and MP3 by content, not by a generic extension',
      () async {
    serve(1, [0xFF, 0xF1, 0x50, 0x80, 1, 2, 3, 4], type: 'audio/aac');
    serve(2, [...'ID3'.codeUnits, 4, 0, 0, 0, 0, 0, 0, 1, 2],
        type: 'audio/mpeg');
    serve(3, [0, 0, 0, 32, ...'ftypM4A '.codeUnits, 1, 2],
        type: 'application/octet-stream');
    final cache = await open();
    expect(await cache.downloadAll([_track(1), _track(2), _track(3)]), 0);
    expect(cache.localUri(1)!.path, endsWith('/1.aac'));
    expect(cache.localUri(2)!.path, endsWith('/2.mp3'));
    expect(cache.localUri(3)!.path, endsWith('/3.m4a'));
  });

  test('a server error is a failed download, not a saved file', () async {
    handlers[1] = (res) async {
      res.statusCode = 500;
      res.write('{"error":"transcode failed"}');
    };
    final cache = await open();

    expect(await cache.download(_track(1)), DownloadState.failed);

    expect(cache.stateOf(1), DownloadState.failed);
    expect(cache.isDownloaded(1), isFalse);
    expect(cache.localUri(1), isNull);
    expect(cache.errorFor(1), 'server answered 500');
    expect(cache.errorFor(1), isNot(contains('secret')));
    expect(dir.listSync().where((f) => !f.path.endsWith('.json')), isEmpty);

    // Retrying once the server is healthy succeeds.
    serve(1, _flac(64));
    expect(await cache.download(_track(1)), DownloadState.done);
    expect(cache.errorFor(1), isNull);
  });

  test('a truncated response is a failure', () async {
    handlers[1] = (res) async {
      // Promise 1000 bytes, send 100, drop the connection.
      final socket = await res.detachSocket(writeHeaders: false);
      socket.add('HTTP/1.1 200 OK\r\nContent-Type: audio/flac\r\n'
              'Content-Length: 1000\r\n\r\n'
          .codeUnits);
      socket.add(_flac(100));
      await socket.flush();
      socket.destroy();
    };
    final cache = await open();
    expect(await cache.download(_track(1)), DownloadState.failed);
    expect(cache.localUri(1), isNull);
    expect(dir.listSync().where((f) => !f.path.endsWith('.json')), isEmpty);
  });

  test('album download: all tracks, at most two at a time, with progress',
      () async {
    var running = 0, peak = 0;
    for (var id = 1; id <= 6; id++) {
      final body = _flac(200 * 1024);
      handlers[id] = (res) async {
        peak = peak < ++running ? running : peak;
        res.contentLength = body.length;
        res.add(body.sublist(0, body.length ~/ 2));
        await res.flush();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        res.add(body.sublist(body.length ~/ 2));
        running--;
      };
    }
    final cache = await open();
    final seen = <DownloadState>{};
    var sawProgress = false;
    cache.addListener(() {
      for (var id = 1; id <= 6; id++) {
        seen.add(cache.stateOf(id));
        final p = cache.progressOf(id);
        if (p != null && p > 0 && p < 1) sawProgress = true;
      }
    });

    final failed =
        await cache.downloadAll([for (var id = 1; id <= 6; id++) _track(id)]);

    expect(failed, 0);
    expect(peak, 2);
    expect(
        seen, containsAll([DownloadState.queued, DownloadState.downloading]));
    expect(sawProgress, isTrue);
    expect([for (var id = 1; id <= 6; id++) cache.isDownloaded(id)],
        everyElement(isTrue));
    expect(cache.downloadedTracks.map((t) => t.id), [1, 2, 3, 4, 5, 6]);
  });

  test('cancelling stops queued and running downloads', () async {
    final release = Completer<void>();
    for (var id = 1; id <= 4; id++) {
      final body = _flac(100 * 1024);
      handlers[id] = (res) async {
        res.contentLength = body.length;
        res.add(body.sublist(0, 1024));
        await res.flush();
        await release.future;
        res.add(body.sublist(1024));
      };
    }
    final cache = await open();
    final all = cache.downloadAll([for (var id = 1; id <= 4; id++) _track(id)]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(cache.stateOf(1), DownloadState.downloading);
    expect(cache.stateOf(4), DownloadState.queued);

    await cache.removeAllOffline([1, 2, 3, 4]);
    release.complete();

    expect(await all, 0); // cancelled, not failed
    expect(cache.downloadedTracks, isEmpty);
    expect([for (var id = 1; id <= 4; id++) cache.stateOf(id)],
        everyElement(DownloadState.none));
    expect(dir.listSync().where((f) => !f.path.endsWith('.json')), isEmpty);
    expect(requests, 2); // the queued ones never hit the server
  });

  test('downloads and their metadata survive a restart', () async {
    serve(1, _flac(64));
    serve(2, _flac(64));
    final a = await open();
    await a.downloadAll([_track(1), _track(2)]);
    await a.removeOffline(2);

    final b = await open(); // fresh launch, no network needed
    expect(b.isDownloaded(1), isTrue);
    expect(b.downloadedTracks.map((t) => t.title), ['Song 1']);
    expect(b.stateOf(2), DownloadState.none);
    expect(b.isCached(2), isTrue); // unpinned file stays as plain cache
  });

  test('resume() finishes downloads an older build left behind', () async {
    // Old layout: ids only, a generic `.audio` file, one track flagged
    // "offline" although its download had failed, and a stray partial file.
    File('${dir.path}/_meta.json').writeAsStringSync(jsonEncode({
      'playCounts': {'1': 3},
      'lastAccess': <String, int>{},
      'offline': [1, 2],
    }));
    File('${dir.path}/1.audio').writeAsBytesSync(_flac(64));
    File('${dir.path}/9.part').writeAsBytesSync([1, 2, 3]);
    serve(2, _flac(64));

    final cache = await open();
    expect(cache.localUri(1)!.path, endsWith('/1.flac'));
    expect(cache.getPlayCount(1), 3);
    expect(cache.stateOf(2), DownloadState.failed);
    expect(File('${dir.path}/9.part').existsSync(), isFalse);

    cache.resume();
    while (!cache.isDownloaded(2) || cache.downloadedTracks.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(cache.downloadedTracks.map((t) => t.title), ['Song 1', 'Song 2']);
  });

  test('clearCache removes everything', () async {
    serve(1, _flac(64));
    final cache = await open();
    await cache.download(_track(1));
    await cache.clearCache();
    expect(cache.downloadedTracks, isEmpty);
    expect(cache.cacheSizeBytes, 0);
    expect(dir.listSync().where((f) => !f.path.endsWith('.json')), isEmpty);
  });
}
