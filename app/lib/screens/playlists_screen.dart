import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../api/api_client.dart';
import '../cache/audio_cache_service.dart';
import '../models/models.dart';
import 'downloads_screen.dart';
import 'liked_songs_screen.dart';
import 'playlist_detail_screen.dart';

class PlaylistsScreen extends StatefulWidget {
  const PlaylistsScreen({super.key});

  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  late Future<List<Playlist>> _future;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _future = context.read<ApiClient>().playlists();
  }

  Future<void> _create() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New playlist'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, ctrl.text.trim()),
              child: const Text('Create')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    await context.read<ApiClient>().createPlaylist(name);
    setState(_reload);
  }

  // Entries that always exist, even when empty: Liked Songs and (where the
  // platform can store audio) Downloads.
  List<Widget> _builtIn(BuildContext context) {
    final cache = context.watch<AudioCacheService>();
    return [
      ListTile(
        leading: const Icon(Icons.favorite, color: Colors.redAccent),
        title: const Text('Liked Songs'),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LikedSongsScreen()),
        ),
      ),
      if (cache.supported)
        ListTile(
          leading: const Icon(Icons.download_done, color: Colors.green),
          title: const Text('Downloads'),
          subtitle: Text('${cache.offlineCount} tracks'),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const DownloadsScreen()),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: FutureBuilder<List<Playlist>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          // Offline (request failed) still shows the built-in entries.
          final playlists = snap.data ?? [];
          final builtIn = _builtIn(context);
          return ListView.builder(
            itemCount: builtIn.length + playlists.length,
            itemBuilder: (context, i) {
              if (i < builtIn.length) return builtIn[i];
              final p = playlists[i - builtIn.length];
              return ListTile(
                leading: const Icon(Icons.queue_music),
                title: Text(p.name),
                subtitle: Text('${p.trackCount} tracks'),
                onTap: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => PlaylistDetailScreen(playlist: p)),
                  );
                  setState(_reload);
                },
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _create,
        child: const Icon(Icons.add),
      ),
    );
  }
}
