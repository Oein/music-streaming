import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../cache/audio_cache_service.dart';
import '../models/models.dart';
import '../screens/track_actions.dart';

/// Small status icon for a track's offline state; nothing when not marked.
class DownloadBadge extends StatelessWidget {
  final int trackId;
  const DownloadBadge({super.key, required this.trackId});

  @override
  Widget build(BuildContext context) {
    final cache = context.watch<AudioCacheService>();
    final Widget icon;
    switch (cache.stateOf(trackId)) {
      case DownloadState.none:
        return const SizedBox.shrink();
      case DownloadState.queued:
        icon = const Icon(Icons.schedule, size: 14, color: Colors.grey);
      case DownloadState.downloading:
        icon = SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(
              strokeWidth: 2, value: cache.progressOf(trackId)),
        );
      case DownloadState.done:
        icon = const Icon(Icons.download_done, size: 14, color: Colors.green);
      case DownloadState.failed:
        icon = Icon(Icons.error_outline,
            size: 14, color: Theme.of(context).colorScheme.error);
    }
    return Padding(padding: const EdgeInsets.only(left: 4), child: icon);
  }
}

/// Downloads a whole track list (an album) for offline use, and shows how far
/// along it is. Tapping while downloading cancels what's left; tapping once
/// everything is downloaded offers to remove it. Hidden where downloads aren't
/// available (web).
class DownloadAllButton extends StatelessWidget {
  final List<Track> tracks;
  const DownloadAllButton({super.key, required this.tracks});

  @override
  Widget build(BuildContext context) {
    final cache = context.watch<AudioCacheService>();
    if (!cache.supported || tracks.isEmpty) return const SizedBox.shrink();

    final states = [for (final t in tracks) cache.stateOf(t.id)];
    final done = states.where((s) => s == DownloadState.done).length;
    final busy = states.any(
        (s) => s == DownloadState.queued || s == DownloadState.downloading);

    if (busy) {
      return FilledButton.tonalIcon(
        onPressed: () => cache.removeAllOffline([
          for (final t in tracks)
            if (cache.stateOf(t.id) != DownloadState.done) t.id,
        ]),
        icon: const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        label: Text('$done/${tracks.length}'),
      );
    }
    if (done == tracks.length) {
      return FilledButton.tonalIcon(
        onPressed: () => _confirmRemove(context, cache),
        icon: const Icon(Icons.download_done),
        label: const Text('Downloaded'),
      );
    }
    return FilledButton.tonalIcon(
      onPressed: () => startDownload(context, tracks),
      icon: const Icon(Icons.download),
      // Some already there, or some failed: say what's still missing.
      label: Text(done == 0 ? 'Download' : 'Download ${tracks.length - done}'),
    );
  }

  Future<void> _confirmRemove(
      BuildContext context, AudioCacheService cache) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove downloads?'),
        content: Text('${tracks.length} track(s) will no longer be '
            'available offline.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove')),
        ],
      ),
    );
    if (remove == true) {
      await cache.removeAllOffline(tracks.map((t) => t.id));
    }
  }
}
