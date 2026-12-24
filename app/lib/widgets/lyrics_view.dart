import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../models/lyrics.dart';
import '../player/player_service.dart';

import '../models/toss_panel_lyrics_motion.dart';
import 'karaoke_line.dart';

const _motion = TossPanelLyricsMotion.centeringDuration;
const _easing = TossPanelLyricsMotion.centeringEasing;
final _japanese = RegExp(r'[぀-ヿ㐀-䶿一-龯]');

class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.lines,
    this.source,
    this.offsetMs = 0,
    this.onMenu,
    this.api,
    this.fontScale = 1,
    this.lineSpacing = 1,
    this.centerY,
    this.contextLines = -1,
    this.estimateTiming = false,
    this.showFurigana = false,
    this.pronunciation = 'none',
    this.translation = '',
  });

  final List<LyricLine> lines;
  final LyricsSource? source;
  final int offsetMs;
  final VoidCallback? onMenu;
  final ApiClient? api;
  final double fontScale;
  // Multiplies the gap between lyric lines, not between wrapped rows of one.
  final double lineSpacing;
  // The screen midpoint expressed in this viewport's coordinates.
  final double? centerY;
  final int contextLines;
  final bool estimateTiming;
  final bool showFurigana;
  final String pronunciation;
  final String translation;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late final _gap = AnimationController(vsync: this);
  late final _lines =
      widget.lines.where((line) => line.text.isNotEmpty).toList();
  late final _startTimes =
      _lines.map((line) => line.position!.inMilliseconds).toList();
  late final _rows = List.generate(_lines.length, (_) => GlobalKey());
  late final _seekTargets = List.generate(_lines.length, (_) => GlobalKey());
  late final _mainText = List.generate(_lines.length, (_) => <GlobalKey>[]);
  late final _gapStarts = _findGapStarts();
  bool _following = true;
  int? _shownGap;
  ({int index, int? gap})? _previousCue;
  Size? _previousSize;
  double _target = 0;
  int _snap = 0;
  int _readingRequest = 0;
  int _translationRequest = 0;
  Map<LyricLine, LyricAnnotation> _readings = {};
  Map<LyricLine, LyricAnnotation> _furigana = {};
  Map<LyricLine, LyricAnnotation> _translations = {};

  @override
  void initState() {
    super.initState();
    _refreshReadings();
    _refreshTranslations();
  }

  Future<void> _refreshReadings() async {
    final request = ++_readingRequest;
    _readings = {};
    _furigana = {};
    final api = widget.api;
    if (api == null || _lines.isEmpty) return;
    final showRuby = widget.showFurigana &&
        _lines.any((line) => _japanese.hasMatch(line.text));
    final hasPronunciation = widget.pronunciation != 'none';
    if (!showRuby && !hasPronunciation && !widget.estimateTiming) return;

    Future<Map<LyricLine, LyricAnnotation>> fetch(String mode,
        {bool estimate = false}) async {
      try {
        return await api.annotateLyrics(widget.lines,
            pronunciation: mode, estimate: estimate);
      } catch (_) {
        return {};
      }
    }

    final result = await Future.wait([
      fetch(showRuby && !hasPronunciation ? 'furigana' : widget.pronunciation,
          estimate: widget.estimateTiming),
      if (showRuby && hasPronunciation) fetch('furigana'),
    ]);
    if (!mounted || request != _readingRequest) return;
    setState(() {
      _readings = result.first;
      if (showRuby) _furigana = result.last;
      _previousSize = null;
    });
  }

  void _refreshTranslations() {
    final request = ++_translationRequest;
    _translations = {};
    final api = widget.api;
    if (api == null || _lines.isEmpty || widget.translation.isEmpty) return;
    unawaited(api
        .annotateLyrics(_lines, translation: widget.translation)
        .then((result) {
      if (!mounted || request != _translationRequest) return;
      setState(() {
        _translations = result;
        _previousSize = null;
      });
    }).catchError((Object _) {}));
  }

  List<int> _findGapStarts() {
    // LRC supplies starts. A timestamped empty line can mark the end of
    // singing. Otherwise use the panel's four-second line-end estimate.
    final starts = <int>[];
    var end = 0;
    for (final line in widget.lines) {
      final time = line.position?.inMilliseconds ?? 0;
      if (line.text.isEmpty) {
        if (starts.isNotEmpty) end = time;
      } else {
        starts.add(end);
        end = line.endMs ?? time + TossPanelLyricsMotion.defaultLineMs;
      }
    }
    return starts;
  }

  @override
  void didUpdateWidget(covariant LyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.offsetMs != widget.offsetMs) {
      _following = true;
      _previousCue = null;
      _previousSize = null;
    }
    if (oldWidget.fontScale != widget.fontScale ||
        oldWidget.lineSpacing != widget.lineSpacing ||
        oldWidget.centerY != widget.centerY) {
      _previousSize = null;
    }
    if (oldWidget.pronunciation != widget.pronunciation ||
        oldWidget.showFurigana != widget.showFurigana ||
        oldWidget.estimateTiming != widget.estimateTiming) {
      _previousSize = null;
      _refreshReadings();
    }
    if (oldWidget.translation != widget.translation) {
      _previousSize = null;
      _refreshTranslations();
    }
  }

  int _gapStart(int index) => index == 0 ? -widget.offsetMs : _gapStarts[index];

  @override
  void dispose() {
    _gap.dispose();
    _scroll.dispose();
    super.dispose();
  }

  ({int index, int? gap}) _cue(Duration position) {
    final at = position.inMilliseconds - widget.offsetMs;
    final base = TossPanelLyricsMotion.activeLineIndex(_startTimes, at);
    final beforeFirstLine = at < _startTimes[base];
    final candidate = beforeFirstLine ? base : base + 1;
    if (candidate < _startTimes.length &&
        TossPanelLyricsMotion.interludeProgress(
                _gapStart(candidate), _startTimes[candidate], at) !=
            null) {
      return (index: candidate, gap: candidate);
    }
    return (index: beforeFirstLine ? -1 : base, gap: null);
  }

  Widget _measureText(int index, int part, Widget text) {
    final keys = _mainText[index];
    if (part == keys.length) keys.add(GlobalKey());
    return KeyedSubtree(key: keys[part], child: text);
  }

  ({double top, double height}) _mainTextBounds(int index, RenderBox row) {
    final container = _seekTargets[index].currentContext?.findRenderObject();
    if (container is! RenderBox || !container.hasSize) {
      return (top: 0, height: row.size.height);
    }
    // Measure the original text inside the row, excluding readings and
    // translations as well as the scroll and stagger transforms.
    double? top;
    var bottom = 0.0;
    for (final key in _mainText[index]) {
      final text = key.currentContext?.findRenderObject();
      if (text is! RenderBox || !text.hasSize) continue;
      final y = text.localToGlobal(Offset.zero, ancestor: container).dy;
      top = top == null ? y : math.min(top, y);
      bottom = math.max(bottom, y + text.size.height);
    }
    return top == null
        ? (top: 0, height: container.size.height)
        : (top: top, height: bottom - top);
  }

  void _moveToCue(
    ({int index, int? gap}) cue, {
    required bool animate,
    required bool reduceMotion,
    required double scale,
    required double centerY,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_following || !_scroll.hasClients || _previousCue != cue)
        return;
      final anchorIndex = cue.index < 0 ? 0 : cue.index;
      final object = _rows[anchorIndex].currentContext?.findRenderObject();
      if (object is! RenderBox || !object.hasSize) return;
      final viewport = RenderAbstractViewport.of(object);
      final top = viewport.getOffsetToReveal(object, 0).offset;
      final viewportHeight = _scroll.position.viewportDimension;
      final focus = cue.gap == null
          ? _mainTextBounds(anchorIndex, object)
          : (
              top: 0.0,
              height: TossPanelLyricsMotion.interludeRowHeight * scale
            );
      // Keep the start readable if a wrapped line is taller than the viewport.
      final minimumInset = (viewportHeight * 0.1).clamp(0.0, 24.0);
      final maximumInset =
          math.max(minimumInset, viewportHeight - minimumInset - focus.height);
      final inset =
          (centerY - focus.height / 2).clamp(minimumInset, maximumInset);
      final target = (top + focus.top - inset)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      setState(() {
        _target = target;
        if (!animate) _snap++;
        if (cue.gap != null) _shownGap = cue.gap;
      });
      if (animate || (!reduceMotion && cue.gap != null && _gap.value == 0)) {
        _gap.animateTo(
          cue.gap == null ? 0 : 1,
          duration:
              cue.gap == null ? TossPanelLyricsMotion.interludeClose : _motion,
          curve: cue.gap == null ? TossPanelLyricsMotion.shrinkEasing : _easing,
        );
      } else {
        _gap.value = cue.gap == null ? 0 : 1;
      }
      if (animate) {
        _scroll.animateTo(target, duration: _motion, curve: _easing);
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  void _movePlain(double progress, bool animate) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_following || !_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent * progress;
      if (animate) {
        _scroll.animateTo(target,
            duration: const Duration(milliseconds: 180), curve: Curves.linear);
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  void _resume() => setState(() {
        _following = true;
        _previousCue = null;
        _previousSize = null;
      });

  void _seekToLine(Duration position) {
    final player = context.read<PlayerService>();
    final target = position + Duration(milliseconds: widget.offsetMs);
    final duration = player.duration;
    player.seek(target.isNegative
        ? Duration.zero
        : duration != null && target > duration
            ? duration
            : target);
    if (!_following) _resume();
  }

  void _seekFromTap(TapUpDetails details) {
    // Stagger and interlude animations can paint lyrics outside their layout
    // rows. Check their transformed bounds in reverse paint order.
    final cue = _cue(context.read<PlayerService>().position);
    for (var i = _lines.length - 1; i >= 0; i--) {
      if (!_withinFocus(i, cue.index)) continue;
      final bounds = _seekTargets[i].currentContext?.findRenderObject();
      final position = _lines[i].position;
      if (position != null &&
          bounds is RenderBox &&
          bounds.hasSize &&
          (Offset.zero & bounds.size)
              .contains(bounds.globalToLocal(details.globalPosition))) {
        _seekToLine(position);
        return;
      }
    }
  }

  bool _withinFocus(int index, int active) =>
      !_following ||
      widget.contextLines < 0 ||
      (index - (active < 0 ? 0 : active)).abs() <= widget.contextLines;

  @override
  Widget build(BuildContext context) {
    if (_lines.isEmpty) return const SizedBox.shrink();
    final synced = _lines.first.position != null;
    final cue = synced
        ? context.select<PlayerService, ({int index, int? gap})>(
            (player) => _cue(player.position))
        : (index: -1, gap: null as int?);
    final progress = synced
        ? null
        : context.select<PlayerService, double?>((player) {
            final total = player.duration?.inMilliseconds ?? 0;
            return total <= 0
                ? null
                : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
          });
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      final layoutChanged = _previousSize != size;
      final centerY =
          (widget.centerY ?? size.height / 2).clamp(0.0, size.height);
      // Toss Panel scales spacing and blur with its canvas, independently
      // of the lyric font size.
      final scale = (size.width / 720).clamp(0.32, 0.85);
      if (_following && synced && (_previousCue != cue || layoutChanged)) {
        final animate = !reduceMotion && !layoutChanged;
        _previousCue = cue;
        _previousSize = size;
        _moveToCue(cue,
            animate: animate,
            reduceMotion: reduceMotion,
            scale: scale,
            centerY: centerY);
      }
      if (_following && !synced && progress != null) {
        _movePlain(progress, !reduceMotion && _previousSize == size);
        _previousSize = size;
      }
      final canFollow = synced || progress != null;
      final showScrollbar = !canFollow || !_following;
      final fontSize = (size.width * 0.102).clamp(25.0, 49.0) *
          widget.fontScale *
          (synced ? 1 : TossPanelLyricsMotion.unsyncedScale);
      // Keep the blur kernel inside the viewport even for left-aligned text.
      final blurGutter = synced
          ? (3 *
                  TossPanelLyricsMotion.focusBlurMaxSteps *
                  TossPanelLyricsMotion.focusBlurStep *
                  scale)
              .ceilToDouble()
          : 0.0;
      Widget moveRow(int index, Widget child) => _LyricMotion(
            key: ValueKey(_snap),
            scroll: _scroll,
            offset: _target,
            enabled: synced && _following && !reduceMotion,
            delay: TossPanelLyricsMotion.staggerMs(
              index < _lines.length ? index : _lines.length - 1,
              cue.index,
            ),
            child: _withInterlude(index, scale, child),
          );

      final view = GestureDetector(
        excludeFromSemantics: true,
        onTapUp: synced ? _seekFromTap : null,
        onSecondaryTap: widget.onMenu,
        onLongPress: widget.onMenu,
        behavior: HitTestBehavior.translucent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.black,
                  Colors.black,
                  Colors.transparent
                ],
                stops: [
                  0,
                  TossPanelLyricsMotion.edgeFadeFraction,
                  1 - TossPanelLyricsMotion.edgeFadeFraction,
                  1
                ],
              ).createShader(bounds),
              child: NotificationListener<UserScrollNotification>(
                onNotification: (notification) {
                  if (canFollow &&
                      _following &&
                      notification.direction != ScrollDirection.idle) {
                    setState(() => _following = false);
                  }
                  return false;
                },
                child: RawScrollbar(
                  controller: _scroll,
                  interactive: false,
                  thumbVisibility: canFollow && !_following,
                  thumbColor:
                      showScrollbar ? Colors.white60 : Colors.transparent,
                  notificationPredicate: (_) => showScrollbar,
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context)
                        .copyWith(scrollbars: false),
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: EdgeInsets.fromLTRB(
                        blurGutter,
                        synced ? centerY : size.height * 0.5,
                        blurGutter,
                        synced ? size.height - centerY : size.height * 0.25,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < _lines.length; i++)
                            Padding(
                              key: _rows[i],
                              padding: EdgeInsets.only(
                                  bottom: TossPanelLyricsMotion.lineGap *
                                      widget.lineSpacing *
                                      scale),
                              child: moveRow(
                                i,
                                _buildLine(
                                  i,
                                  cue,
                                  fontSize,
                                  scale,
                                  synced,
                                  reduceMotion || layoutChanged,
                                ),
                              ),
                            ),
                          if (widget.source case final LyricsSource source)
                            moveRow(
                              _lines.length,
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                child: Text(
                                  'Lyrics source · ${source.label}',
                                  style: const TextStyle(
                                      color: Colors.white60, fontSize: 12),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (canFollow && !_following)
              Positioned(
                right: 4,
                bottom: 6,
                child: FilledButton.tonalIcon(
                  onPressed: _resume,
                  icon: const Icon(Icons.my_location, size: 16),
                  label: const Text('Follow lyrics'),
                ),
              ),
          ],
        ),
      );
      return Semantics(onLongPress: widget.onMenu, child: view);
    });
  }

  Widget _withInterlude(int index, double scale, Widget line) {
    final gapIndex = _shownGap;
    if (!_following || gapIndex == null) return line;
    // Leave the measured lyric positions intact. The gap opens at the next
    // lyric's anchor and shifts the lyrics below it as it grows.
    final dots = index == gapIndex
        ? _InterludeDots(
            start: _gapStart(gapIndex),
            end: _lines[gapIndex].position!.inMilliseconds,
            scale: scale,
            offsetMs: widget.offsetMs,
            openness: _gap,
          )
        : null;
    return AnimatedBuilder(
      animation: _gap,
      child: line,
      builder: (context, child) {
        final height = (TossPanelLyricsMotion.interludeRowHeight +
                TossPanelLyricsMotion.lineGap * widget.lineSpacing) *
            scale *
            _gap.value;
        final anchor = TossPanelLyricsMotion.anchorTop(height, 0, _gap.value);
        return Transform.translate(
          offset: Offset(0, -anchor),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Transform.translate(
                offset: Offset(0, index >= gapIndex ? height : 0),
                child: child,
              ),
              if (dots != null) Positioned(top: 0, left: 0, child: dots),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLine(
    int index,
    ({int index, int? gap}) cue,
    double fontSize,
    double scale,
    bool synced,
    bool reduceMotion,
  ) {
    final active = cue.gap == null && cue.index == index;
    final distance = (index - cue.index)
        .abs()
        .clamp(0, TossPanelLyricsMotion.focusBlurMaxSteps);
    final color = !synced || active
        ? Colors.white
        : index < cue.index
            ? Colors.white
                .withValues(alpha: TossPanelLyricsMotion.pastLineAlpha)
            : const Color(0x73FFFFFF);
    final line = _lines[index];
    final position = line.position;
    final nextLineMs =
        index + 1 < _lines.length && synced ? _startTimes[index + 1] : null;
    final reading = _readings[line];
    final translation = _translations[line]?.translation;
    final segments = line.segments.isNotEmpty
        ? line.segments
        : reading?.segments ?? const <LyricSegment>[];
    final karaoke = active && _following && segments.isNotEmpty;
    final readings = widget.pronunciation != 'none'
        ? reading?.readings ?? const <LyricReading>[]
        : const <LyricReading>[];
    final ruby = _furigana[line]?.readings ?? const <LyricReading>[];
    final sigma = synced &&
            _following &&
            (index - cue.index).abs() <= TossPanelLyricsMotion.renderWindow
        ? distance * TossPanelLyricsMotion.focusBlurStep * scale
        : 0.0;
    final text = TweenAnimationBuilder<double>(
      tween: Tween(end: sigma),
      duration: reduceMotion || !_following ? Duration.zero : _motion,
      curve: _easing,
      child: AnimatedDefaultTextStyle(
        duration: reduceMotion ? Duration.zero : _motion,
        curve: _easing,
        style: TextStyle(
          fontFamily: 'Pretendard',
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          height: 70 / 54,
          letterSpacing: -0.8 * fontSize / 54,
          color: _following ? color : Colors.white,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (readings.isEmpty && ruby.isEmpty)
              _measureText(
                  index,
                  0,
                  karaoke
                      ? KaraokeLine(
                          line: LyricLine(
                              line.text, position, line.endMs, segments),
                          nextLineMs: nextLineMs,
                          scale: scale,
                          offsetMs: widget.offsetMs,
                        )
                      : Text(line.text))
            else
              _readingLine(
                index,
                line,
                readings: readings,
                ruby: ruby,
                segments: karaoke ? segments : const [],
                fontSize: fontSize,
                scale: scale,
                endMs: line.endMs ??
                    nextLineMs ??
                    context.read<PlayerService>().duration?.inMilliseconds,
              ),
            if (reading?.pronunciation case final String pronunciation
                when pronunciation.isNotEmpty)
              Text(pronunciation, style: TextStyle(fontSize: fontSize * 0.48)),
            if (translation != null && translation.isNotEmpty)
              Text(translation,
                  style: TextStyle(
                      fontSize: fontSize * 0.48, fontWeight: FontWeight.w500)),
          ],
        ),
      ),
      builder: (context, blur, child) => ImageFiltered(
        enabled: blur > 0.05,
        imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: child,
      ),
    );
    if (position == null) return text;
    final tappable = Semantics(
      key: _seekTargets[index],
      button: true,
      onTap: () => _seekToLine(position),
      child: MouseRegion(cursor: SystemMouseCursors.click, child: text),
    );
    if (widget.contextLines < 0) return tappable;
    final visible = _withinFocus(index, cue.index);
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration:
            reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
        child: tappable,
      ),
    );
  }

  Widget _readingLine(
    int index,
    LyricLine line, {
    required List<LyricReading> readings,
    required List<LyricReading> ruby,
    required List<LyricSegment> segments,
    required double fontSize,
    required double scale,
    required int? endMs,
  }) {
    final rubyStyle = TextStyle(fontSize: fontSize * 0.42);
    final phoneticStyle = TextStyle(fontSize: fontSize * 0.48);
    final rubySpans = _readingSpans(ruby);
    var measured = 0;

    Widget original(int from, int to, String reading) {
      final text = line.text.substring(from, to);
      final timed = _readingSegments(line, segments, from, to, endMs);
      final base = _measureText(
        index,
        measured++,
        timed.isEmpty
            ? Text(text)
            : KaraokeLine(
                line: LyricLine(text, line.position, endMs, timed),
                nextLineMs: null,
                scale: scale,
                offsetMs: widget.offsetMs,
              ),
      );
      if (rubySpans.isEmpty) return base;
      return Column(mainAxisSize: MainAxisSize.min, children: [
        if (reading.isEmpty)
          SizedBox(height: rubyStyle.fontSize! * (70 / 54))
        else
          Text(reading, style: rubyStyle, textAlign: TextAlign.center),
        base,
      ]);
    }

    if (readings.isEmpty) {
      return Wrap(children: [
        for (final span in rubySpans) original(span.start, span.end, span.text),
      ]);
    }

    return Wrap(children: [
      for (final word in _readingSpans(readings))
        Column(mainAxisSize: MainAxisSize.min, children: [
          if (rubySpans.isEmpty)
            original(word.start, word.end, '')
          else
            Wrap(children: [
              for (final span in rubySpans)
                if (span.start < word.end && span.end > word.start)
                  original(
                    math.max(span.start, word.start),
                    math.min(span.end, word.end),
                    span.start >= word.start && span.end <= word.end
                        ? span.text
                        : '',
                  ),
            ]),
          if (word.text.isNotEmpty)
            _wordPronunciation(
                line, word, segments, endMs, phoneticStyle, scale),
        ]),
    ]);
  }

  List<({int start, int end, String text})> _readingSpans(
      List<LyricReading> readings) {
    final spans = <({int start, int end, String text})>[];
    var start = 0;
    for (final reading in readings) {
      final end = start + reading.base.length;
      spans.add((start: start, end: end, text: reading.text));
      start = end;
    }
    return spans;
  }

  Widget _wordPronunciation(
    LyricLine line,
    ({int start, int end, String text}) word,
    List<LyricSegment> segments,
    int? endMs,
    TextStyle style,
    double scale,
  ) {
    final timed = _readingSegments(line, segments, word.start, word.end, endMs);
    final covered =
        timed.fold(0, (length, part) => length + part.end - part.start);
    if (covered != word.end - word.start ||
        timed.isEmpty ||
        timed.last.endMs! <= timed.first.startMs) {
      return Text(word.text, style: style, textAlign: TextAlign.center);
    }
    // Toss Panel sweeps each phonetic word over the interval of its original
    // word. The two scripts can use different numbers of glyphs.
    return KaraokeLine(
      line: LyricLine(word.text, line.position, endMs, [
        LyricSegment(
            0, word.text.length, timed.first.startMs, timed.last.endMs),
      ]),
      nextLineMs: null,
      scale: scale,
      offsetMs: widget.offsetMs,
      textStyle: style,
      splitGlyphs: false,
    );
  }

  List<LyricSegment> _readingSegments(LyricLine line,
      List<LyricSegment> segments, int start, int end, int? endMs) {
    final result = <LyricSegment>[];
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      if (segment.end <= start || segment.start >= end) continue;
      final from = segment.start.clamp(start, end);
      final to = segment.end.clamp(start, end);
      final stop = segment.endMs ??
          (i + 1 < segments.length ? segments[i + 1].startMs : null) ??
          endMs ??
          segment.startMs;
      final chars =
          line.text.substring(segment.start, segment.end).characters.length;
      int at(int letter) =>
          segment.startMs +
          ((stop - segment.startMs) *
                  line.text.substring(segment.start, letter).characters.length /
                  chars)
              .floor();
      result.add(LyricSegment(from - start, to - start, at(from), at(to)));
    }
    return result;
  }
}

class _InterludeDots extends StatefulWidget {
  const _InterludeDots({
    required this.start,
    required this.end,
    required this.scale,
    required this.offsetMs,
    required this.openness,
  });

  final int start;
  final int end;
  final double scale;
  final int offsetMs;
  final Animation<double> openness;

  @override
  State<_InterludeDots> createState() => _InterludeDotsState();
}

class _InterludeDotsState extends State<_InterludeDots>
    with SingleTickerProviderStateMixin {
  late final _frames = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void dispose() {
    _frames.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    final continuous = context.select<PlayerService, bool>(
      (player) => player.hasContinuousPosition,
    );
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: widget.openness,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _InterludePainter(
            player: player,
            openness: widget.openness,
            start: widget.start,
            end: widget.end,
            offsetMs: widget.offsetMs,
            scale: widget.scale,
            repaint: Listenable.merge([player, widget.openness, _frames]),
          ),
        ),
      ),
      builder: (context, child) {
        final open = widget.openness.value;
        if (open > 0 && continuous && !reduceMotion) {
          if (!_frames.isAnimating) _frames.repeat();
        } else if (_frames.isAnimating) {
          _frames.stop();
        }
        if (open == 0) return const SizedBox.shrink();
        return Semantics(
          label: 'Instrumental break',
          child: SizedBox(
            height:
                TossPanelLyricsMotion.interludeRowHeight * widget.scale * open,
            width: (3 * TossPanelLyricsMotion.dotCell +
                    2 * TossPanelLyricsMotion.dotGap * open) *
                widget.scale,
            child: child,
          ),
        );
      },
    );
  }
}

class _InterludePainter extends CustomPainter {
  _InterludePainter({
    required this.player,
    required this.openness,
    required this.start,
    required this.end,
    required this.offsetMs,
    required this.scale,
    required super.repaint,
  });

  final PlayerService player;
  final Animation<double> openness;
  final int start;
  final int end;
  final int offsetMs;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    // Sample the player's clock at paint time, between position stream events.
    final at = player.precisePosition.inMilliseconds - offsetMs;
    final span = end - start;
    final progress = span > 0 ? ((at - start) / span).clamp(0.0, 1.0) : 1.0;
    final open = openness.value;
    final cell = TossPanelLyricsMotion.dotCell * scale;
    final step = cell + TossPanelLyricsMotion.dotGap * scale * open;
    final baseRadius = TossPanelLyricsMotion.dotSize *
        scale *
        (size.height / cell).clamp(0.0, 1.0) /
        2;
    final paint = Paint();
    for (var index = 0; index < 3; index++) {
      final dot = TossPanelLyricsMotion.dot(index, progress, open);
      canvas.drawCircle(
        Offset(cell / 2 + step * index, size.height / 2),
        baseRadius * dot.scale,
        paint..color = Colors.white.withValues(alpha: dot.alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_InterludePainter oldDelegate) =>
      player != oldDelegate.player ||
      openness != oldDelegate.openness ||
      start != oldDelegate.start ||
      end != oldDelegate.end ||
      offsetMs != oldDelegate.offsetMs ||
      scale != oldDelegate.scale;
}

class _LyricMotion extends StatelessWidget {
  const _LyricMotion({
    super.key,
    required this.scroll,
    required this.offset,
    required this.enabled,
    required this.delay,
    required this.child,
  });

  final ScrollController scroll;
  final double offset;
  final bool enabled;
  final int delay;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final total = _motion.inMilliseconds + delay;
    // The scrollbar uses the shared scroll position. The paint offset lets
    // each upcoming lyric start its move after its own delay.
    return TweenAnimationBuilder<double>(
      tween: Tween(end: offset),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: _easing),
      child: child,
      builder: (context, value, child) => AnimatedBuilder(
        animation: scroll,
        child: child,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, (scroll.hasClients ? scroll.offset : 0) - value),
          child: child,
        ),
      ),
    );
  }
}
