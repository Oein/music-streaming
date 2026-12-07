import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../cache/audio_cache_service.dart';
import '../player/player_service.dart';
import '../widgets/mini_player.dart';
import '../widgets/safe_sides.dart';
import '../widgets/track_cover.dart';
import '../widgets/track_tile.dart';

// Built-in playlist of everything downloaded for offline use. The list comes
// from the device, not the server, so it also opens with no connection.
class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final tracks = context.watch<AudioCacheService>().downloadedTracks;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Downloads'),
        actions: [
          IconButton(
            icon: const Icon(Icons.play_arrow),
            tooltip: 'Play all',
            onPressed: tracks.isEmpty
                ? null
                : () => context.read<PlayerService>().playQueue(tracks),
          ),
        ],
      ),
      bottomNavigationBar: const MiniPlayer(),
      body: SafeSides(
        child: tracks.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'No downloads yet.\n'
                    'Use Download on an album or in a song\'s ⋮ menu.',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ListView.builder(
                itemCount: tracks.length,
                itemBuilder: (context, i) => TrackTile(
                  track: tracks[i],
                  leading: TrackCover(coverArtId: tracks[i].coverArtId),
                  onTap: () => context
                      .read<PlayerService>()
                      .playQueue(tracks, startIndex: i),
                ),
              ),
      ),
    );
  }
}
