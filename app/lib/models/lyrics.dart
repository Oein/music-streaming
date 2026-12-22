class LyricLine {
  const LyricLine(this.text, [this.position]);

  final String text;
  final Duration? position;
}

final _timestamp = RegExp(r'\[(\d+):([0-5]\d)(?:[.:](\d{1,3}))?\]');
final _offset = RegExp(r'\[offset:\s*([+-]?\d+)\s*\]', caseSensitive: false);
final _metadata = RegExp(r'^\s*\[[a-z]+:[^\]]*\]\s*$', caseSensitive: false);

List<LyricLine> parseLyrics({String? synced, String? plain}) {
  final offset = int.tryParse(_offset.firstMatch(synced ?? '')?[1] ?? '') ?? 0;
  final timed = <LyricLine>[];
  final untimed = <LyricLine>[];
  for (final row in (synced ?? '').replaceFirst('\uFEFF', '').split('\n')) {
    if (_metadata.hasMatch(row)) continue;
    final stamps = _timestamp.allMatches(row);
    final text = row.replaceAll(_timestamp, '').trim();
    if (text.isNotEmpty) untimed.add(LyricLine(text));
    for (final stamp in stamps) {
      final milliseconds = int.parse(stamp[1]!) * 60000 +
          int.parse(stamp[2]!) * 1000 +
          int.parse((stamp[3] ?? '').padRight(3, '0')) -
          offset;
      timed.add(LyricLine(text, Duration(milliseconds: milliseconds)));
    }
  }
  if (timed.any((line) => line.text.isNotEmpty)) {
    timed.sort((a, b) => a.position!.compareTo(b.position!));
    return timed;
  }
  if (plain == null || plain.trim().isEmpty) return untimed;
  return [
    for (final row in plain.split('\n'))
      if (row.trim().isNotEmpty) LyricLine(row.trim()),
  ];
}
