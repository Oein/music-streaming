import 'dart:math' as math;

import 'package:flutter/animation.dart';

// Port of Toss Panel's LyricsView.kt, IntroDots.kt and
// LyricsPresentation.activeLineIndex. The values and timing math are kept
// together so both the row renderer and the progress indicator use them.
abstract final class TossPanelLyricsMotion {
  static const centeringDuration = Duration(milliseconds: 500);
  static const centeringEasing = Cubic(0.16, 1, 0.3, 1);
  static const activeLineAnchor = 0.3;
  static const edgeFadeFraction = 0.10;
  static const defaultLineMs = 4000;
  static const interludeMinGapMs = 4000;
  static const interludeClose = Duration(milliseconds: 190);
  static const shrinkEasing = Cubic(0.4, 0, 0.7, 0.2);
  static const focusBlurStep = 3.0;
  static const focusBlurMaxSteps = 3;
  static const renderWindow = 14;
  static const lineGap = 24.0;
  static const unsyncedScale = 0.82;
  static const dotSize = 26.0;
  static const dotCell = 40.0;
  static const dotGap = 10.0;
  static const interludeRowHeight = 64.0;
  static const pastLineAlpha = 0.55;

  static int activeLineIndex(List<int> startTimes, int position) {
    var low = 0;
    var high = startTimes.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (startTimes[middle] <= position) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low > 0 ? low - 1 : 0;
  }

  static int staggerMs(int lineIndex, int activeIndex) =>
      (lineIndex - activeIndex).clamp(0, 9) * 30;

  static double? interludeProgress(int gapStart, int gapEnd, int position) {
    final length = gapEnd - gapStart;
    if (length < interludeMinGapMs ||
        position < gapStart ||
        position >= gapEnd) {
      return null;
    }
    return math.min(1.0, math.max(0.0, (position - gapStart) / length));
  }

  // KaraokeMotion.segmentFill quantizes short fills to 25 steps and
  // notes of at least 700 ms to 50.
  static double segmentFill(int start, int end, int position) {
    if (end <= start) return position >= start ? 1 : 0;
    if (position <= start) return 0;
    if (position >= end) return 1;
    final steps = end - start >= 700 ? 50 : 25;
    return (((position - start) / (end - start)) * steps).round() / steps;
  }

  static const glyphLift = 4.0;

  static double anchorTop(double lineTop, double dotsTop, double openness) =>
      lineTop + (dotsTop - lineTop) * openness;

  static ({double scale, double alpha}) dot(
      int index, double progress, double openness) {
    const pulseTail = 0.2;
    const pulseDepth = 0.3;
    const slot = 1 / 3;
    final tail = ((progress - (1 - pulseTail)) / pulseTail).clamp(0.0, 1.0);
    final pulse = 1 + pulseDepth * tail * tail * openness;
    final local = ((progress - slot * index) / slot).clamp(0.0, 1.0);
    return (
      scale: (0.55 + 0.45 * local) * pulse * openness,
      alpha: (0.3 + 0.7 * local) * (0.45 + 0.55 * openness),
    );
  }
}
