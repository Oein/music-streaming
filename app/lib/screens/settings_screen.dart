import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../cache/audio_cache_service.dart';
import '../settings/settings_service.dart';
import '../update/update_dialog.dart';
import '../update/update_service.dart';
import '../widgets/safe_sides.dart';
import '../widgets/snap_slider.dart';

enum _Section {
  playback('Playback', Icons.play_circle_outline),
  lyrics('Lyrics', Icons.lyrics_outlined),
  library('Library', Icons.library_music_outlined),
  cache('Cache', Icons.storage_outlined),
  updates('Updates', Icons.system_update_outlined);

  const _Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  static final _routes = Expando<MaterialPageRoute<void>>();

  static void open(NavigatorState navigator) {
    if (_routes[navigator]?.isActive == true) return;
    final route =
        MaterialPageRoute<void>(builder: (_) => const SettingsScreen());
    _routes[navigator] = route;
    navigator.push(route);
  }

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  var _section = _Section.playback;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsService>();
    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), centerTitle: false),
      body: SafeSides(
        child: LayoutBuilder(builder: (context, constraints) {
          if (constraints.maxWidth < 600) {
            return ListView(
              children: [
                for (final section in _Section.values) ...[
                  if (section != _Section.values.first) const Divider(),
                  _SectionHeader(section.label),
                  ..._items(section, settings),
                ],
              ],
            );
          }
          final theme = Theme.of(context);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: (constraints.maxWidth * 0.23).clamp(156.0, 224.0),
                child: Material(
                  color: theme.colorScheme.surfaceContainerLow,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 16, 12, 16),
                    children: [
                      for (final section in _Section.values)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            selected: section == _section,
                            selectedTileColor:
                                theme.colorScheme.secondaryContainer,
                            selectedColor:
                                theme.colorScheme.onSecondaryContainer,
                            leading: Icon(section.icon),
                            title: Text(section.label),
                            onTap: () => setState(() => _section = section),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 740),
                    child: ListView(
                      key: PageStorageKey(_section),
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Text(_section.label,
                              style: theme.textTheme.headlineSmall),
                        ),
                        ..._items(_section, settings),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        }),
      ),
    );
  }

  List<Widget> _items(_Section section, SettingsService settings) =>
      switch (section) {
        _Section.playback => _playback(settings),
        _Section.lyrics => _lyrics(settings),
        _Section.library => _library(settings),
        _Section.cache => _cache(settings),
        _Section.updates => _updates(settings),
      };

  List<Widget> _playback(SettingsService s) => [
        ListTile(
          title: const Text('Preload upcoming tracks'),
          subtitle: Text(
              'Buffer ${s.preloadCount} track(s) ahead for gapless playback'),
        ),
        Slider(
          value: s.preloadCount.toDouble(),
          min: 1,
          max: 10,
          divisions: 9,
          label: '${s.preloadCount}',
          onChanged: (v) => s.update(preloadCount: v.round()),
        ),
        ListTile(
          title: const Text('Max buffer / cache'),
          subtitle: Text('${s.maxCacheMB} MB'),
        ),
        Slider(
          value: s.maxCacheMB.toDouble(),
          min: 64,
          max: 4096,
          divisions: 63,
          label: '${s.maxCacheMB} MB',
          onChanged: (v) => s.update(maxCacheMB: (v / 64).round() * 64),
        ),
        SwitchListTile(
          title: const Text('Show loading indicator'),
          subtitle: const Text('Display a spinner while buffering'),
          value: s.showLoadingIndicator,
          onChanged: (v) => s.update(showLoadingIndicator: v),
        ),
        SwitchListTile(
          title: const Text('Play as AAC'),
          subtitle: const Text(
              'Transcode lossless (FLAC/WAV) to AAC — smaller & smoother, '
              'but lossy quality'),
          value: s.forceAac,
          onChanged: (v) => s.update(forceAac: v),
        ),
      ];

  List<Widget> _lyrics(SettingsService s) => [
        SwitchListTile(
          title: const Text('Show lyrics by default'),
          subtitle: const Text('Open Now Playing with lyrics when available'),
          value: s.showLyricsByDefault,
          onChanged: (value) => s.update(showLyricsByDefault: value),
        ),
        SnapSlider(
          label: 'Lyrics text size',
          value: s.lyricsFontScale,
          marks: {0.85: 'S', 1.0: 'M', 1.2: 'L'},
          onChanged: (value) => s.update(lyricsFontScale: value),
        ),
        SnapSlider(
          label: 'Lyrics line spacing',
          value: s.lyricsLineSpacing,
          marks: {
            0.5: 'Tight',
            1.0: 'Default',
            2.0: 'Wide',
            3.0: 'Extra wide'
          },
          onChanged: (value) => s.update(lyricsLineSpacing: value),
        ),
        _choice(
          'Lines above and below',
          s.lyricsContextLines,
          const {
            -1: 'All',
            0: 'Focused line only',
            1: '1 each',
            2: '2 each',
            3: '3 each',
            4: '4 each'
          },
          (value) => s.update(lyricsContextLines: value),
          subtitle: 'Applies while following the current lyric',
        ),
        _choice(
          'Show lyrics after inactivity',
          s.lyricsFullscreenDelay,
          const {0: 'Off', 10: '10 seconds', 30: '30 seconds', 60: '1 minute'},
          (value) => s.update(lyricsFullscreenDelay: value),
          subtitle: 'Switch from the album cover while playing',
        ),
        SwitchListTile(
          title: const Text('Estimated karaoke timing'),
          subtitle: const Text(
              'Animate individual characters when only line timing is available'),
          value: s.estimateLyricTiming,
          onChanged: (value) => s.update(estimateLyricTiming: value),
        ),
        SwitchListTile(
          title: const Text('Furigana (ruby)'),
          subtitle: const Text('Show kana above Japanese kanji'),
          value: s.showLyricFurigana,
          onChanged: (value) => s.update(showLyricFurigana: value),
        ),
        _choice(
          'Pronunciation below lyrics',
          s.lyricsPronunciation,
          const {
            'none': 'Off',
            'hangul': 'Japanese in Hangul',
            'romaji': 'Japanese in romaji',
            'hiragana': 'Hiragana',
            'katakana': 'Katakana',
            'romaja': 'Korean in romaja',
            'pinyin': 'Chinese pinyin',
          },
          (value) => s.update(lyricsPronunciation: value),
        ),
        _choice(
          'Translation',
          s.lyricsTranslation,
          const {
            '': 'Off',
            'ko': 'Korean',
            'en': 'English',
            'ja': 'Japanese',
            'zh-CN': 'Chinese (Simplified)',
            'zh-TW': 'Chinese (Traditional)',
            'es': 'Spanish',
            'fr': 'French',
            'de': 'German',
            'it': 'Italian',
            'ru': 'Russian',
            'pt': 'Portuguese',
            'vi': 'Vietnamese',
            'th': 'Thai',
            'id': 'Indonesian',
          },
          (value) => s.update(lyricsTranslation: value),
          subtitle: 'Uses Google Translate when enabled',
        ),
      ];

  Widget _choice<T extends Object>(
    String label,
    T value,
    Map<T, String> options,
    ValueChanged<T> onChanged, {
    String? subtitle,
  }) {
    final selection = options[value] ?? options.values.first;
    return ListTile(
      title: Text(label),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 100),
            child:
                Text(selection, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
      onTap: () async {
        final result = await showDialog<T>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: Text(label),
            children: [
              for (final option in options.entries)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, option.key),
                  child: Text(option.value),
                ),
            ],
          ),
        );
        if (result != null && mounted) onChanged(result);
      },
    );
  }

  List<Widget> _library(SettingsService s) => [
        SwitchListTile(
          title: const Text('Album list view'),
          subtitle: const Text('Show albums as a list instead of a grid'),
          value: s.albumListView,
          onChanged: (v) => s.update(albumListView: v),
        ),
        ListTile(
          title: const Text('Album sort'),
          subtitle: Text({
                'name': 'Name',
                'artist': 'Artist',
                'year': 'Year',
                'added': 'Recently added',
              }[s.albumSort] ??
              s.albumSort),
          trailing: const Icon(Icons.arrow_drop_down),
          onTap: () async {
            final val = await showDialog<String>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: const Text('Sort albums by'),
                children: [
                  for (final e in [
                    ('name', 'Name'),
                    ('artist', 'Artist'),
                    ('year', 'Year'),
                    ('added', 'Recently added')
                  ])
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, e.$1),
                      child: Text(e.$2),
                    ),
                ],
              ),
            );
            if (val != null) s.update(albumSort: val);
          },
        ),
      ];

  List<Widget> _cache(SettingsService s) => [
        Builder(builder: (context) {
          final cache = context.watch<AudioCacheService>();
          return Column(children: [
            ListTile(
              title: const Text('Audio cache'),
              subtitle: Text(
                  '${cache.cacheSizeMB.toStringAsFixed(1)} MB used of ${s.maxCacheMB} MB'),
            ),
            Slider(
              value: s.maxCacheMB.toDouble(),
              min: 64,
              max: 4096,
              divisions: 63,
              label: '${s.maxCacheMB} MB',
              onChanged: (v) => s.update(maxCacheMB: (v / 64).round() * 64),
            ),
            ListTile(
              title: const Text('Clear cache'),
              subtitle: const Text('Remove all cached and downloaded audio'),
              trailing: const Icon(Icons.delete_outline),
              onTap: () async {
                await cache.clearCache();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Cache cleared')));
                }
              },
            ),
          ]);
        }),
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Changing preload or cache settings restarts the current playback.',
            style: TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ),
      ];

  List<Widget> _updates(SettingsService s) => [
        Builder(builder: (context) {
          final updates = context.watch<UpdateService>();
          final update = updates.available;
          return ListTile(
            title: Text(update == null
                ? 'Check for updates'
                : 'Version ${update.version} is available'),
            subtitle: Text(switch (updates.status) {
              UpdateStatus.checking => 'Checking…',
              UpdateStatus.downloading =>
                'Downloading… ${(updates.progress * 100).round()}%',
              UpdateStatus.installing => 'Installing…',
              UpdateStatus.idle => updates.error ??
                  [
                    'Current version: ${updates.currentVersion ?? 'unknown'}',
                    if (updates.checked && update == null) 'Up to date',
                  ].join(' · '),
            }),
            trailing: Icon(
                update == null ? Icons.refresh : Icons.system_update_outlined),
            onTap: () =>
                update == null ? updates.check() : showUpdateDialog(context),
          );
        }),
        SwitchListTile(
          title: const Text('Check automatically'),
          subtitle: const Text('Look for a new version while the app is open'),
          value: s.autoCheckUpdates,
          onChanged: (v) => s.update(autoCheckUpdates: v),
        ),
      ];
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(title,
            style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.bold)),
      );
}
