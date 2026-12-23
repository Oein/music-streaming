import 'package:yaml/yaml.dart';

class LyricLine {
  const LyricLine(this.text,
      [this.position, this.endMs, this.segments = const []]);

  final String text;
  final Duration? position;
  final int? endMs;
  final List<LyricSegment> segments;
}

class LyricSegment {
  const LyricSegment(this.start, this.end, this.startMs, this.endMs);

  final int start;
  final int end;
  final int startMs;
  final int? endMs;
}

typedef LyricReading = ({String base, String text});

class LyricAnnotation {
  LyricAnnotation.fromJson(Map<String, dynamic> json, String original)
      : pronunciation = json['pronunciation'] as String?,
        translation = json['translation'] as String?,
        readings = [
          for (final part in json['readings'] as List? ?? const [])
            (base: part['base'] as String, text: part['text'] as String),
        ],
        segments = _annotationSegments(json['syllables'] as List?, original);

  final String? pronunciation;
  final String? translation;
  final List<LyricReading> readings;
  final List<LyricSegment> segments;

  static List<LyricSegment> _annotationSegments(List? units, String original) {
    if (units == null) return const [];
    final segments = <LyricSegment>[];
    var cursor = 0;
    for (final unit in units) {
      final text = unit['text'] as String;
      if (!original.startsWith(text, cursor)) return const [];
      final end = cursor + text.length;
      segments.add(LyricSegment(
          cursor, end, unit['startTime'] as int, unit['endTime'] as int));
      cursor = end;
    }
    return cursor == original.length ? segments : const [];
  }
}

typedef LyricsData = ({
  String? synced,
  String? plain,
  String? lyricsfile,
  LyricsSource? source,
  bool disabled,
});

enum LyricsSource {
  lrclib('LRCLIB'),
  sidecar('Library LRC file'),
  embedded('Embedded in audio'),
  imported('Imported LRC file'),
  saved('Saved lyrics');

  const LyricsSource(this.label);
  final String label;

  static LyricsSource? fromJson(Object? value) {
    for (final source in values) {
      if (source.name == value) return source;
    }
    return null;
  }
}

final _timestamp = RegExp(r'\[(\d+):([0-5]\d)(?:[.:](\d{1,3}))?\]');
final _inlineTimestamp = RegExp(r'<(\d+):([0-5]\d)(?:[.:](\d{1,3}))?>');
final _offset = RegExp(r'\[offset:\s*([+-]?\d+)\s*\]', caseSensitive: false);
final _metadata = RegExp(
  r'^(?:\s*\[(?:ti|ar|al|au|by|offset|re|ve|length|id|la|language|tool):[^\]]*\])+\s*$',
  caseSensitive: false,
);
final _lineBreak = RegExp(r'\r\n|\n|\r');

bool _isMetadata(String text) => _metadata.hasMatch(text.trim());

int _milliseconds(RegExpMatch stamp) =>
    int.parse(stamp[1]!) * 60000 +
    int.parse(stamp[2]!) * 1000 +
    int.parse((stamp[3] ?? '').padRight(3, '0'));

List<LyricLine> parseLyrics(
    {String? synced, String? plain, String? lyricsfile}) {
  final detailed = _parseLyricsfile(lyricsfile);
  if (detailed.any((line) => line.segments.isNotEmpty)) return detailed;

  final hasSynced = synced?.trim().isNotEmpty ?? false;
  final source = hasSynced ? synced! : plain ?? '';
  final offset = int.tryParse(_offset.firstMatch(source)?[1] ?? '') ?? 0;
  final timed = <LyricLine>[];
  final untimed = <LyricLine>[];
  for (final row in source.replaceFirst('\uFEFF', '').split(_lineBreak)) {
    final stamps = _timestamp.allMatches(row).toList();
    final content = row.replaceAll(_timestamp, '');
    final text = content.replaceAll(_inlineTimestamp, '').trim();
    if (_isMetadata(text)) continue;
    if (text.isNotEmpty) untimed.add(LyricLine(text));
    if (stamps.isEmpty) continue;

    final inline = _inlineTimestamp.allMatches(content).toList();
    // Enhanced LRC follows Toss Panel's absolute word times. For a repeated
    // line tag, replay the same offsets from that occurrence of the line.
    final firstStart = _milliseconds(stamps.first);
    for (final stamp in stamps) {
      final start = _milliseconds(stamp);
      final shift = start - firstStart - offset;
      final segments = <LyricSegment>[];
      var cursor = content
          .substring(0, inline.isEmpty ? 0 : inline.first.start)
          .trimLeft()
          .length;
      int? end;
      if (cursor > 0) {
        segments.add(LyricSegment(0, cursor, start - offset, start - offset));
      }
      for (var index = 0; index < inline.length; index++) {
        final tag = inline[index];
        final next = index + 1 < inline.length ? inline[index + 1] : null;
        final chunk = content.substring(tag.end, next?.start);
        // Drop whitespace outside the final display string.
        var begin = cursor;
        if (begin == 0) begin = -(chunk.length - chunk.trimLeft().length);
        final finish = (begin + chunk.length).clamp(0, text.length);
        final from = _milliseconds(tag) + shift;
        final to = next == null ? null : _milliseconds(next) + shift;
        if (finish > begin.clamp(0, text.length)) {
          segments
              .add(LyricSegment(begin.clamp(0, text.length), finish, from, to));
        } else if (next == null && chunk.trim().isEmpty) {
          end = from;
        }
        cursor = finish;
      }
      timed.add(LyricLine(
          text, Duration(milliseconds: start - offset), end, segments));
    }
  }
  if (timed.any((line) => line.text.isNotEmpty)) {
    return timed..sort((a, b) => a.position!.compareTo(b.position!));
  }
  if (detailed.any((line) => line.text.trim().isNotEmpty)) return detailed;
  if (!hasSynced || plain == null || plain.trim().isEmpty) return untimed;
  return [
    for (final row in plain.split(_lineBreak))
      if (row.trim().isNotEmpty && !_isMetadata(row.replaceAll(_timestamp, '')))
        LyricLine(row.trim()),
  ];
}

List<LyricLine> _parseLyricsfile(String? source) {
  if (source == null || source.isEmpty) return [];
  try {
    final document = loadYaml(source);
    if (document is! Map || document['lines'] is! List) return [];
    final lines = <LyricLine>[];
    for (final row in document['lines'] as List) {
      if (row is! Map) continue;
      final text = row['text'];
      final start = row['start_ms'];
      if (text is! String || start is! int || start < 0 || _isMetadata(text)) {
        continue;
      }
      final segments = <LyricSegment>[];
      final words = row['words'];
      if (words is List) {
        var cursor = 0;
        for (final word in words) {
          if (word is! Map) continue;
          final value = word['text'];
          final from = word['start_ms'];
          if (value is! String || value.isEmpty || from is! int || from < 0)
            continue;
          final index = text.indexOf(value, cursor);
          if (index < 0) continue;
          cursor = index + value.length;
          segments.add(LyricSegment(
              index, cursor, from, _endAfter(word['end_ms'], from)));
        }
      }
      lines.add(LyricLine(text, Duration(milliseconds: start),
          _endAfter(row['end_ms'], start), segments));
    }
    return lines..sort((a, b) => a.position!.compareTo(b.position!));
  } on YamlException {
    return [];
  }
}

int? _endAfter(Object? value, int start) =>
    value is int && value >= start ? value : null;

class LyricMatch {
  const LyricMatch({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    required this.synced,
    this.wordSynced = false,
  });

  factory LyricMatch.fromJson(Map<String, dynamic> json) => LyricMatch(
        id: json['id'] as int,
        title: json['trackName'] as String,
        artist: json['artistName'] as String,
        album: json['albumName'] as String? ?? '',
        duration: Duration(seconds: (json['duration'] as num?)?.round() ?? 0),
        synced: json['synced'] == true,
        wordSynced: json['wordSynced'] == true,
      );

  final int id;
  final String title;
  final String artist;
  final String album;
  final Duration duration;
  final bool synced;
  final bool wordSynced;
}
