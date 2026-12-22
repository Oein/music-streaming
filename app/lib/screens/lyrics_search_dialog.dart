import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../models/lyrics.dart';
import '../models/models.dart';

class LyricsSearchDialog extends StatefulWidget {
  const LyricsSearchDialog({super.key, required this.api, required this.track});

  final ApiClient api;
  final Track track;

  @override
  State<LyricsSearchDialog> createState() => _LyricsSearchDialogState();
}

class _LyricsSearchDialogState extends State<LyricsSearchDialog> {
  late final _query = TextEditingController(text: widget.track.title);
  List<LyricMatch> _matches = [];
  LyricMatch? _selected;
  bool _loading = false;
  bool _failed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _query.text.trim();
    if (query.isEmpty) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _failed = false;
      _selected = null;
    });
    try {
      final matches = (await widget.api
              .searchLyrics(query)
              .timeout(const Duration(seconds: 8)))
          .toList();
      if (widget.track.duration case final duration? when duration > 0) {
        matches.sort((a, b) => (a.duration.inMilliseconds - duration * 1000)
            .abs()
            .compareTo((b.duration.inMilliseconds - duration * 1000).abs()));
      }
      if (!mounted || request != _request) return;
      setState(() {
        _matches = matches;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    return AlertDialog(
      title: const Text('Find lyrics online'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(track.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 8),
            TextField(
              controller: _query,
              maxLength: 256,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                labelText: 'Search LRCLIB',
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: 'Search',
                  icon: const Icon(Icons.search),
                  onPressed: _search,
                ),
              ),
              onSubmitted: (_) => _search(),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: _loading
                  ? const LinearProgressIndicator()
                  : _failed
                      ? const Text('Lyrics search is unavailable. Try again.')
                      : _matches.isEmpty
                          ? const Text('No matching lyrics.')
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: _matches.length,
                              itemBuilder: (context, index) {
                                final match = _matches[index];
                                final minutes = match.duration.inMinutes;
                                final seconds = (match.duration.inSeconds % 60)
                                    .toString()
                                    .padLeft(2, '0');
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(_selected == match
                                      ? Icons.radio_button_checked
                                      : Icons.radio_button_unchecked),
                                  title: Text(match.title),
                                  subtitle: Text([
                                    match.artist,
                                    if (match.album.isNotEmpty) match.album,
                                    if (match.duration > Duration.zero)
                                      '$minutes:$seconds',
                                    match.wordSynced
                                        ? 'Word-synced'
                                        : match.synced
                                            ? 'Synced'
                                            : 'Plain text',
                                  ]
                                      .where((part) => part.isNotEmpty)
                                      .join(' · ')),
                                  onTap: () =>
                                      setState(() => _selected = match),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _selected == null
              ? null
              : () => Navigator.pop(context, _selected!.id),
          child: const Text('Use lyrics'),
        ),
      ],
    );
  }
}
