import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/lyrics.dart';
import '../models/toss_panel_lyrics_motion.dart';
import '../player/player_service.dart';

class KaraokeLine extends StatefulWidget {
  const KaraokeLine({
    super.key,
    required this.line,
    required this.nextLineMs,
    required this.scale,
    required this.offsetMs,
    this.textStyle,
    this.splitGlyphs = true,
  });

  final LyricLine line;
  final int? nextLineMs;
  final double scale;
  final int offsetMs;
  final TextStyle? textStyle;
  final bool splitGlyphs;

  @override
  State<KaraokeLine> createState() => _KaraokeLineState();
}

class _KaraokeLineState extends State<KaraokeLine>
    with SingleTickerProviderStateMixin {
  late final _frames = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );
  _KaraokePainter? _painter;

  @override
  void dispose() {
    _frames.dispose();
    _painter?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    final animate = context
        .select<PlayerService, bool>((player) => player.hasContinuousPosition);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (animate && !reduceMotion) {
      if (!_frames.isAnimating) _frames.repeat();
    } else {
      _frames.stop();
    }

    final style = DefaultTextStyle.of(context)
        .style
        .merge(widget.textStyle)
        .copyWith(color: Colors.white);
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final endMs = widget.line.endMs ??
        widget.nextLineMs ??
        player.duration?.inMilliseconds;
    final lift =
        reduceMotion ? 0.0 : TossPanelLyricsMotion.glyphLift * widget.scale;
    final signature = (
      line: widget.line,
      endMs: endMs,
      offsetMs: widget.offsetMs,
      splitGlyphs: widget.splitGlyphs,
      lift: lift,
      style: style,
      textScaler: textScaler,
      direction: direction,
      locale: locale,
      player: player,
    );
    if (_painter?.signature != signature) {
      _painter?.dispose();
      _painter = _KaraokePainter(
        signature: signature,
        repaint: Listenable.merge([player, _frames]),
      );
    }
    return RepaintBoundary(
      child: CustomPaint(
        painter: _painter,
        child: Text(
          widget.line.text,
          style: style.copyWith(color: Colors.transparent),
          locale: locale,
          textScaler: textScaler,
          textDirection: direction,
        ),
      ),
    );
  }
}

typedef _PaintInputs = ({
  LyricLine line,
  int? endMs,
  int offsetMs,
  bool splitGlyphs,
  double lift,
  TextStyle style,
  TextScaler textScaler,
  TextDirection direction,
  Locale? locale,
  PlayerService player,
});

class _KaraokePainter extends CustomPainter {
  _KaraokePainter({
    required this.signature,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final _PaintInputs signature;
  late final _text = _createTextPainter(Colors.white);
  late final _dim = _createTextPainter(const Color(0x73FFFFFF));
  late final _timings =
      _glyphTimings(signature.line, signature.endMs, signature.splitGlyphs);
  double? _width;
  List<({ui.TextBox box, int startMs, int endMs})> _glyphs = [];
  late Path _untimed;

  TextPainter _createTextPainter(Color color) => TextPainter(
        text: TextSpan(
            text: signature.line.text,
            style: signature.style.copyWith(color: color)),
        textDirection: signature.direction,
        textScaler: signature.textScaler,
        locale: signature.locale,
      );

  void dispose() {
    _text.dispose();
    _dim.dispose();
  }

  void _layout(Size size) {
    if (_width == size.width) return;
    _width = size.width;
    _text.layout(minWidth: size.width, maxWidth: size.width);
    _dim.layout(minWidth: size.width, maxWidth: size.width);
    _glyphs = [
      for (final glyph in _timings)
        for (final box in _text.getBoxesForSelection(
          TextSelection(baseOffset: glyph.start, extentOffset: glyph.end),
        ))
          (box: box, startMs: glyph.startMs, endMs: glyph.endMs),
    ];
    final timed = Path();
    for (final glyph in _glyphs) {
      timed.addRect(glyph.box.toRect());
    }
    _untimed = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      timed,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    _layout(size);
    final position =
        signature.player.precisePosition.inMilliseconds - signature.offsetMs;
    final lift = signature.lift;
    final pending = Path();
    final sung = Path();
    for (final glyph in _glyphs) {
      final box = glyph.box.toRect();
      final fill = TossPanelLyricsMotion.segmentFill(
          glyph.startMs, glyph.endMs, position);
      if (fill == 1) {
        sung.addRect(box);
      } else if (fill == 0) {
        pending.addRect(box);
      } else {
        final offset = lift * (1 - fill);
        final width = box.width * fill;
        final left = glyph.box.direction == TextDirection.ltr
            ? box.left
            : box.right - width;
        _paint(canvas, _dim, Path()..addRect(box), offset);
        _paint(
            canvas,
            _text,
            Path()..addRect(Rect.fromLTWH(left, box.top, width, box.height)),
            offset);
      }
    }
    _paint(canvas, _text, _untimed, 0);
    _paint(canvas, _text, sung, 0);
    _paint(canvas, _dim, pending, lift);
  }

  void _paint(Canvas canvas, TextPainter painter, Path clip, double lift) {
    canvas.save();
    canvas.translate(0, lift);
    canvas.clipPath(clip);
    painter.paint(canvas, Offset.zero);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_KaraokePainter oldDelegate) =>
      signature != oldDelegate.signature;
}

List<({int start, int end, int startMs, int endMs})> _glyphTimings(
  LyricLine line,
  int? lineEndMs,
  bool splitGlyphs,
) {
  final glyphs = <({int start, int end, int startMs, int endMs})>[];
  for (var index = 0; index < line.segments.length; index++) {
    final segment = line.segments[index];
    final startMs = segment.startMs;
    final next =
        index + 1 < line.segments.length ? line.segments[index + 1] : null;
    final endMs = math.max(
        startMs, segment.endMs ?? next?.startMs ?? lineEndMs ?? startMs);
    final text = line.text.substring(segment.start, segment.end);
    final letters = splitGlyphs ? text.characters.toList() : [text];
    var offset = segment.start;
    for (var i = 0; i < letters.length; i++) {
      final length = letters[i].length;
      // KaraokeSegment distributes the known interval across graphemes.
      glyphs.add((
        start: offset,
        end: offset + length,
        startMs: startMs + (endMs - startMs) * i ~/ letters.length,
        endMs: startMs + (endMs - startMs) * (i + 1) ~/ letters.length,
      ));
      offset += length;
    }
  }
  return glyphs;
}
