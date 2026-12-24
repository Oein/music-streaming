import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Switches between two layouts of the same content by moving what they share.
///
/// Every [Morph] with a tag present in both layouts glides from its place in
/// one to its place in the other; [MorphFade] brings in what only one of them
/// has. A single progress value drives everything, so reversing half-way just
/// turns back from wherever the elements are.
class MorphStage extends StatefulWidget {
  const MorphStage({
    super.key,
    required this.showSecond,
    required this.first,
    required this.second,
  });

  final bool showSecond;
  final Widget first;

  /// May become null together with [showSecond] turning false; the last one is
  /// kept until it has animated out.
  final Widget? second;

  @override
  State<MorphStage> createState() => _MorphStageState();
}

class _MorphStageState extends State<MorphStage>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
    value: widget.showSecond ? 1 : 0,
  )..addStatusListener((status) {
      // Settled: drop the layout that is no longer visible.
      if (!status.isAnimating) setState(() {});
    });
  late final _position = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOutCubicEmphasized,
    reverseCurve: Curves.easeInOutCubicEmphasized.flipped,
  );
  late final _morphs = _Morphs(_controller, _position)
    ..showSecond = widget.showSecond;
  late Widget? _second = widget.second;

  @override
  void didUpdateWidget(MorphStage old) {
    super.didUpdateWidget(old);
    _second = widget.second ?? _second;
    if (old.showSecond == widget.showSecond) return;
    _morphs.showSecond = widget.showSecond;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.showSecond ? 1 : 0;
    } else if (widget.showSecond) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _position.dispose();
    _controller.dispose();
    super.dispose();
  }

  Widget _side(bool second, Widget child) {
    final active = second == widget.showSecond;
    return KeyedSubtree(
      key: ValueKey(second),
      child: ExcludeSemantics(
        excluding: !active,
        child: IgnorePointer(
          ignoring: !active,
          child: HeroMode(
            enabled: active,
            child: _MorphScope(morphs: _morphs, second: second, child: child),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final moving = _controller.isAnimating;
    final second = _second;
    final sides = [
      if (moving || !widget.showSecond) _side(false, widget.first),
      if (second != null && (moving || widget.showSecond)) _side(true, second),
    ];
    return Stack(
      fit: StackFit.expand,
      // The incoming layout goes on top; it paints the moving elements.
      children: widget.showSecond ? sides : sides.reversed.toList(),
    );
  }
}

/// Positions of the tagged elements in both layouts.
class _Morphs {
  _Morphs(this.progress, this.position);

  final Animation<double> progress;
  final Animation<double> position;
  bool showSecond = false;
  final _elements = <(Object, bool), _RenderMorph>{};

  _RenderMorph? find(Object tag, bool second) => _elements[(tag, second)];

  /// Only one of the two copies of an element is painted: the incoming one,
  /// except on the very first frame, before the layouts could be compared.
  bool paints(bool second) =>
      (second == showSecond) != (progress.value == (showSecond ? 0 : 1));
}

class _MorphScope extends InheritedWidget {
  const _MorphScope(
      {required this.morphs, required this.second, required super.child});

  final _Morphs morphs;
  final bool second;

  static _MorphScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MorphScope>();

  @override
  bool updateShouldNotify(_MorphScope old) =>
      morphs != old.morphs || second != old.second;
}

/// An element that both layouts of a [MorphStage] contain.
class Morph extends StatelessWidget {
  const Morph({super.key, required this.tag, required this.child})
      : textWidth = null,
        centered = false,
        builder = null;

  /// For a line of text [textWidth] wide inside a possibly wider box: follows
  /// the text itself and scales it evenly, whatever the box does.
  const Morph.text({
    super.key,
    required this.tag,
    required double this.textWidth,
    required this.centered,
    required this.child,
  }) : builder = null;

  /// Tells [builder] how much the element is being scaled, so it can keep
  /// corners and shadows at their real size.
  const Morph.builder({super.key, required this.tag, required this.builder})
      : textWidth = null,
        centered = false,
        child = null;

  final Object tag;
  final Widget? child;
  final double? textWidth;
  final bool centered;
  final Widget Function(BuildContext context, double scale)? builder;

  @override
  Widget build(BuildContext context) {
    final scope = _MorphScope.of(context);
    if (scope == null) return child ?? builder!(context, 1);
    final morphs = scope.morphs;
    return _MorphBox(
      morphs: morphs,
      tag: tag,
      second: scope.second,
      textWidth: textWidth,
      centered: centered,
      child: child ??
          AnimatedBuilder(
            animation: morphs.position,
            builder: (context, _) => builder!(context,
                morphs.find(tag, scope.second)?.currentWidthScale ?? 1),
          ),
    );
  }
}

/// Content that only its own layout of a [MorphStage] has.
class MorphFade extends StatelessWidget {
  const MorphFade({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = _MorphScope.of(context);
    if (scope == null) return child;
    final progress = scope.morphs.progress;
    return FadeTransition(
      // Appears once the shared elements have mostly cleared the way, and is
      // gone before they come back.
      opacity: (scope.second ? progress : ReverseAnimation(progress))
          .drive(CurveTween(curve: const Interval(0.65, 1))),
      child: child,
    );
  }
}

class _MorphBox extends SingleChildRenderObjectWidget {
  const _MorphBox({
    required this.morphs,
    required this.tag,
    required this.second,
    required this.textWidth,
    required this.centered,
    required super.child,
  });

  final _Morphs morphs;
  final Object tag;
  final bool second;
  final double? textWidth;
  final bool centered;

  @override
  _RenderMorph createRenderObject(BuildContext context) =>
      _RenderMorph(morphs, tag, second, textWidth, centered);

  @override
  void updateRenderObject(BuildContext context, _RenderMorph renderObject) =>
      renderObject.update(textWidth, centered);
}

class _RenderMorph extends RenderProxyBox {
  _RenderMorph(
      this._morphs, this._tag, this._second, this._textWidth, this._centered);

  // The stage and side of an element never change: each side has its own key.
  final _Morphs _morphs;
  final Object _tag;
  final bool _second;
  double? _textWidth;
  bool _centered;

  // Kept apart from [size], which may not be read while others lay out.
  Size _laidOut = Size.zero;

  void update(double? textWidth, bool centered) {
    if (textWidth == _textWidth && centered == _centered) return;
    _textWidth = textWidth;
    _centered = centered;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _morphs._elements[(_tag, _second)] = this;
    _morphs.position.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    if (_morphs.find(_tag, _second) == this) {
      _morphs._elements.remove((_tag, _second));
    }
    _morphs.position.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    _laidOut = size;
  }

  _RenderMorph? get _counterpart {
    if (!_morphs.progress.isAnimating) return null;
    final other = _morphs.find(_tag, !_second);
    return other == null || other._laidOut.isEmpty || _laidOut.isEmpty
        ? null
        : other;
  }

  double get currentWidthScale {
    final other = _counterpart;
    if (other == null) return 1;
    final here = _laidOut.width, there = other._laidOut.width;
    final t = _second ? 1 - _morphs.position.value : _morphs.position.value;
    return (here + (there - here) * t) / here;
  }

  Rect get _content {
    final textWidth = _textWidth;
    if (textWidth == null) return Offset.zero & _laidOut;
    final width = math.min(textWidth, _laidOut.width);
    return Rect.fromLTWH(_centered ? (_laidOut.width - width) / 2 : 0, 0, width,
        _laidOut.height);
  }

  /// Where to paint the child right now, in this box's coordinates.
  Matrix4? get _transform {
    final other = _counterpart;
    if (other == null) return null;
    final own = _content;
    final there =
        MatrixUtils.transformRect(other.getTransformTo(this), other._content);
    final t = _second ? 1 - _morphs.position.value : _morphs.position.value;
    final now = Rect.lerp(own, there, t)!;
    final scaleY = now.height / own.height;
    final scaleX = _textWidth != null ? scaleY : now.width / own.width;
    return Matrix4.translationValues(now.left, now.top, 0)
      ..multiply(Matrix4.diagonal3Values(scaleX, scaleY, 1))
      ..multiply(Matrix4.translationValues(-own.left, -own.top, 0));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final transform = _transform;
    if (transform == null) {
      layer = null;
      super.paint(context, offset);
    } else if (_morphs.paints(_second)) {
      layer = context.pushTransform(
          needsCompositing, offset, transform, super.paint,
          oldLayer: layer as TransformLayer?);
    } else {
      layer = null;
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final own = _transform;
    if (own != null) transform.multiply(own);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: _transform,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );
}
