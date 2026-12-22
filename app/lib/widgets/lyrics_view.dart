import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';

import '../models/lyrics.dart';
import '../player/player_service.dart';

const _anchor = 0.30;
const _motion = Duration(milliseconds: 500);
const _easing = Cubic(0.16, 1, 0.3, 1);

class LyricsView extends StatefulWidget {
  const LyricsView({super.key, required this.lines});

  final List<LyricLine> lines;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  final _scroll = ScrollController();
  late final _rows = List.generate(widget.lines.length, (_) => GlobalKey());
  bool _following = true;
  int? _previousIndex;
  Size? _previousSize;
  double _target = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int _activeIndex(Duration position) {
    var low = 0;
    var high = widget.lines.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (widget.lines[mid].position! <= position) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low - 1;
  }

  void _follow(int index, {required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_following ||
          !_scroll.hasClients ||
          _previousIndex != index) return;
      final object =
          _rows[index < 0 ? 0 : index].currentContext?.findRenderObject();
      if (object == null) return;
      final viewport = RenderAbstractViewport.of(object);
      final top = viewport.getOffsetToReveal(object, 0).offset;
      final target = (top - _scroll.position.viewportDimension * _anchor)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      if (target != _target) setState(() => _target = target);
      if (animate) {
        _scroll.animateTo(target, duration: _motion, curve: _easing);
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final synced = widget.lines.first.position != null;
    final index = synced
        ? context.select<PlayerService, int>(
            (player) => _activeIndex(player.position))
        : -1;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      if (_following &&
          synced &&
          (_previousIndex != index || _previousSize != size)) {
        final animate =
            !reduceMotion && _previousIndex != null && _previousSize == size;
        _previousIndex = index;
        _previousSize = size;
        _follow(index, animate: animate);
      }
      return Stack(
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
              stops: [0, 0.09, 0.87, 1],
            ).createShader(bounds),
            child: NotificationListener<UserScrollNotification>(
              onNotification: (notification) {
                if (synced &&
                    _following &&
                    notification.direction != ScrollDirection.idle) {
                  setState(() => _following = false);
                }
                return false;
              },
              child: SingleChildScrollView(
                controller: _scroll,
                padding: EdgeInsets.only(
                  top: size.height * (synced ? _anchor : 0.09),
                  bottom: size.height * (synced ? 1 - _anchor : 0.15),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < widget.lines.length; i++)
                      Padding(
                        key: _rows[i],
                        padding: const EdgeInsets.only(bottom: 17),
                        child: _LyricMotion(
                          scroll: _scroll,
                          offset: _target,
                          enabled: synced && _following && !reduceMotion,
                          delay: (i - index).clamp(0, 9) * 30,
                          child: InkWell(
                            onTap: widget.lines[i].position == null ||
                                    widget.lines[i].text.isEmpty
                                ? null
                                : () {
                                    final player =
                                        context.read<PlayerService>();
                                    final position = widget.lines[i].position!;
                                    player.seek(position.isNegative
                                        ? Duration.zero
                                        : position);
                                    setState(() {
                                      _following = true;
                                      _previousIndex = null;
                                    });
                                  },
                            child: AnimatedDefaultTextStyle(
                              duration: reduceMotion ? Duration.zero : _motion,
                              curve: _easing,
                              style: TextStyle(
                                height: 1.21,
                                fontSize:
                                    (size.width * 0.075).clamp(22.0, 42.0),
                                fontWeight: FontWeight.w800,
                                color: !synced || i == index
                                    ? Colors.white
                                    : i < index
                                        ? Colors.white54
                                        : Colors.white70,
                              ),
                              child: Text(widget.lines[i].text),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (synced && !_following)
            Positioned(
              right: 4,
              bottom: 6,
              child: FilledButton.tonalIcon(
                onPressed: () => setState(() {
                  _following = true;
                  _previousIndex = null;
                }),
                icon: const Icon(Icons.my_location, size: 16),
                label: const Text('Follow lyrics'),
              ),
            ),
        ],
      );
    });
  }
}

class _LyricMotion extends StatelessWidget {
  const _LyricMotion({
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
    // Compensate for the shared scroll position with each row's staggered offset.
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
