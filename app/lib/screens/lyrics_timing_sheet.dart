import 'package:flutter/material.dart';

Future<int?> showLyricsTimingSheet(
  BuildContext context, {
  required int initialOffsetMs,
  required ValueChanged<int> onPreview,
}) {
  return showModalBottomSheet<int>(
    context: context,
    barrierColor: Colors.black26,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => _LyricsTimingSheet(
      initialOffsetMs: initialOffsetMs,
      onPreview: onPreview,
    ),
  );
}

class _LyricsTimingSheet extends StatefulWidget {
  const _LyricsTimingSheet({
    required this.initialOffsetMs,
    required this.onPreview,
  });

  final int initialOffsetMs;
  final ValueChanged<int> onPreview;

  @override
  State<_LyricsTimingSheet> createState() => _LyricsTimingSheetState();
}

class _LyricsTimingSheetState extends State<_LyricsTimingSheet> {
  late final _offset = TextEditingController(text: '${widget.initialOffsetMs}');

  int? get _value => int.tryParse(_offset.text.trim(), radix: 10);

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  void _preview() {
    setState(() {});
    if (_value case final int value) widget.onPreview(value);
  }

  void _setOffset(int offsetMs) {
    _offset.text = '$offsetMs';
    _preview();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Lyrics timing',
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 4),
                const Text('Positive values delay the lyrics.'),
                const SizedBox(height: 12),
                Row(
                  children: [
                    IconButton.outlined(
                      tooltip: 'Earlier by 100 ms',
                      onPressed: () =>
                          _setOffset((_value ?? widget.initialOffsetMs) - 100),
                      icon: const Icon(Icons.remove),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _offset,
                        decoration: const InputDecoration(
                          labelText: 'Offset',
                          suffixText: 'ms',
                          border: OutlineInputBorder(),
                        ),
                        keyboardType:
                            const TextInputType.numberWithOptions(signed: true),
                        onChanged: (_) => _preview(),
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton.outlined(
                      tooltip: 'Later by 100 ms',
                      onPressed: () =>
                          _setOffset((_value ?? widget.initialOffsetMs) + 100),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                OverflowBar(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _value == 0 ? null : () => _setOffset(0),
                      child: const Text('Reset'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: _value == null
                          ? null
                          : () => Navigator.pop(context, _value),
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
