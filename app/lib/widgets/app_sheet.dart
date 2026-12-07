import 'package:flutter/material.dart';

/// Modal bottom sheet used for every action list in the app.
///
/// Insets: the sheet's surface runs to the screen edges, while its content
/// stays clear of the gesture / navigation bar at the bottom and of the notch
/// or cutout at the sides (landscape) and top. It is as tall as its content —
/// the stock sheet caps height at 9/16 of the screen, which cut the last
/// actions off on short phones — and [children] scroll under the pinned
/// [header] once they no longer fit (small screens, landscape, long lists).
Future<T?> showAppSheet<T>(
  BuildContext context, {
  Widget? header,
  required List<Widget> Function(BuildContext sheetContext) children,
}) {
  return showModalBottomSheet<T>(
    context: context,
    // Size to content instead of the 9/16 cap; the list below scrolls.
    isScrollControlled: true,
    // Keeps the sheet out of the top/left/right insets. The bottom inset is
    // left to the content so the surface still paints behind the system bar.
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (header != null) ...[header, const Divider(height: 1)],
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: children(sheetContext),
            ),
          ),
        ],
      ),
    ),
  );
}
