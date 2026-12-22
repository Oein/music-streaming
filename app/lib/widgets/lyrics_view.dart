import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../models/lyrics.dart';
import '../player/player_service.dart';

import '../models/toss_panel_lyrics_motion.dart';
import 'karaoke_line.dart';

const _anchor = TossPanelLyricsMotion.activeLineAnchor;
const _motion = TossPanelLyricsMotion.centeringDuration;
const _easing = TossPanelLyricsMotion.centeringEasing;

class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.lines,
    this.source,
    this.offsetMs = 0,
    this.onMenu,
  });

  final List<LyricLine> lines;
  final LyricsSource? source;
  final int offsetMs;
  final VoidCallback? onMenu;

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
  late final _gapStarts = _findGapStarts();
  bool _following = true;
  int? _shownGap;
  ({int index, int? gap})? _previousCue;
  Size? _previousSize;
  double _target = 0;
  int _snap = 0;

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

  void _moveToCue(
    ({int index, int? gap}) cue, {
    required bool animate,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_following || !_scroll.hasClients || _previousCue != cue)
        return;
      final anchorIndex = cue.index < 0 ? 0 : cue.index;
      final object = _rows[anchorIndex].currentContext?.findRenderObject();
      if (object == null) return;
      final viewport = RenderAbstractViewport.of(object);
      final top = viewport.getOffsetToReveal(object, 0).offset;
      final target = (top - _scroll.position.viewportDimension * _anchor)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      setState(() {
        _target = target;
        if (!animate) _snap++;
        if (cue.gap != null) _shownGap = cue.gap;
      });
      if (animate) {
        _gap.animateTo(
          cue.gap == null ? 0 : 1,
          duration:
              cue.gap == null ? TossPanelLyricsMotion.interludeClose : _motion,
          curve: cue.gap == null ? TossPanelLyricsMotion.shrinkEasing : _easing,
        );
        _scroll.animateTo(target, duration: _motion, curve: _easing);
      } else {
        _gap.value = cue.gap == null ? 0 : 1;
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
      if (_following &&
          synced &&
          (_previousCue != cue || _previousSize != size)) {
        final animate = !reduceMotion && _previousSize == size;
        _previousCue = cue;
        _previousSize = size;
        _moveToCue(cue, animate: animate);
      }
      if (_following && !synced && progress != null) {
        _movePlain(progress, !reduceMotion && _previousSize == size);
        _previousSize = size;
      }
      final canFollow = synced || progress != null;
      final showScrollbar = !canFollow || !_following;
      final fontSize = (size.width * 0.102).clamp(25.0, 49.0) *
          (synced ? 1 : TossPanelLyricsMotion.unsyncedScale);
      // Toss Panel scales spacing and blur with its canvas, independently
      // of the lyric font size.
      final scale = (size.width / 720).clamp(0.32, 0.85);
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

      return GestureDetector(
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
                      padding: EdgeInsets.only(
                        top: size.height * (synced ? _anchor : 0.5),
                        bottom: size.height * (synced ? 1 - _anchor : 0.25),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < _lines.length; i++)
                            Padding(
                              key: _rows[i],
                              padding: EdgeInsets.only(
                                  bottom:
                                      TossPanelLyricsMotion.lineGap * scale),
                              child: moveRow(
                                i,
                                _buildLine(
                                  i,
                                  cue,
                                  fontSize,
                                  scale,
                                  synced,
                                  reduceMotion,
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
                TossPanelLyricsMotion.lineGap) *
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
    final position = _lines[index].position;
    final sigma = synced &&
            _following &&
            (index - cue.index).abs() <= TossPanelLyricsMotion.renderWindow
        ? distance * TossPanelLyricsMotion.focusBlurStep * scale
        : 0.0;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: position == null
          ? null
          : () {
              final player = context.read<PlayerService>();
              final target = position + Duration(milliseconds: widget.offsetMs);
              final duration = player.duration;
              player.seek(target.isNegative
                  ? Duration.zero
                  : duration != null && target > duration
                      ? duration
                      : target);
              if (!_following) _resume();
            },
      child: TweenAnimationBuilder<double>(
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
          child: active && _following && _lines[index].segments.isNotEmpty
              ? KaraokeLine(
                  line: _lines[index],
                  nextLineMs:
                      index + 1 < _lines.length ? _startTimes[index + 1] : null,
                  scale: scale,
                  offsetMs: widget.offsetMs,
                )
              : Text(_lines[index].text),
        ),
        builder: (context, blur, child) => ImageFiltered(
          enabled: blur > 0.05,
          imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: child,
        ),
      ),
    );
  }
}

class _InterludeDots extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final progress = context.select<PlayerService, double>((player) {
      final span = end - start;
      if (span <= 0) return 1;
      return ((player.position.inMilliseconds - offsetMs - start) / span)
          .clamp(0.0, 1.0);
    });
    return AnimatedBuilder(
      animation: openness,
      builder: (context, _) {
        final open = openness.value;
        if (open == 0) return const SizedBox.shrink();
        return Semantics(
          label: 'Instrumental break',
          child: SizedBox(
            height: TossPanelLyricsMotion.interludeRowHeight * scale * open,
            child: Row(
              children: [
                for (var index = 0; index < 3; index++) ...[
                  if (index > 0)
                    SizedBox(
                        width: TossPanelLyricsMotion.dotGap * scale * open),
                  SizedBox(
                    width: TossPanelLyricsMotion.dotCell * scale,
                    child: Center(
                      child: Builder(builder: (context) {
                        final dot =
                            TossPanelLyricsMotion.dot(index, progress, open);
                        final diameter =
                            TossPanelLyricsMotion.dotSize * scale * dot.scale;
                        return DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: dot.alpha),
                          ),
                          child: SizedBox.square(dimension: diameter),
                        );
                      }),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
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
