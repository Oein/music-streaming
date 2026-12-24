import 'package:flutter/material.dart';

/// A continuous slider that catches on a few labelled values. It spans from the
/// first to the last of [marks], which must be in ascending order.
class SnapSlider extends StatelessWidget {
  const SnapSlider({
    super.key,
    required this.label,
    required this.value,
    required this.marks,
    required this.onChanged,
  });

  final String label;
  final double value;
  final Map<double, String> marks;
  final ValueChanged<double> onChanged;

  // Fraction of the track around a mark that snaps to it. Must stay below the
  // slider's 5% keyboard step, or arrow keys could never leave a mark.
  static const _reach = 0.035;
  // Slider insets its track by the overlay radius.
  static const _inset = 24.0;

  static String _percent(double value) => '${(value * 100).round()}%';

  double _snap(double raw) {
    final reach = (marks.keys.last - marks.keys.first) * _reach;
    for (final mark in marks.keys) {
      if ((raw - mark).abs() <= reach) return mark;
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final min = marks.keys.first;
    final max = marks.keys.last;
    final current = value.clamp(min, max);
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(title: Text(label), trailing: Text(_percent(current))),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: _inset),
              ),
              child: Slider(
                value: current,
                min: min,
                max: max,
                semanticFormatterCallback: _percent,
                onChanged: (raw) => onChanged(_snap(raw)),
              ),
            ),
            SizedBox(
              height: 28,
              child: LayoutBuilder(
                builder: (context, constraints) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final MapEntry(key: mark, value: name)
                        in marks.entries)
                      Positioned(
                        left: _inset +
                            (constraints.maxWidth - 2 * _inset) *
                                (mark - min) /
                                (max - min),
                        child: FractionalTranslation(
                          translation: const Offset(-0.5, 0),
                          child: Column(children: [
                            Container(
                                width: 2, height: 6, color: colors.outline),
                            const SizedBox(height: 2),
                            Text(
                              name,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.2,
                                color: mark == current
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ]),
        ),
      ],
    );
  }
}
