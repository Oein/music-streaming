import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:provider/provider.dart';
import '../api/api_client.dart';
import '../models/models.dart';
import '../models/lyrics.dart';
import '../player/player_service.dart';
import '../remote/remote_service.dart';
import '../remote/device_picker.dart';
import '../favorites/favorites_service.dart';
import '../settings/settings_service.dart';
import '../widgets/app_sheet.dart';
import '../widgets/blurred_background.dart';
import '../widgets/marquee_text.dart';
import '../widgets/morph_stage.dart';
import '../widgets/lyrics_view.dart';
import 'lyrics_search_dialog.dart';
import 'lyrics_timing_sheet.dart';
import 'queue_screen.dart';
import 'track_actions.dart' show addToPlaylistFlow;
import '../widgets/cover_image.dart';

// Now Playing, cloned from the "beautifulfullscreen" design
// (github.com/Oein/beautifulfullscreen): a blurred cover-art background, the
// square cover beside big bold title + artist, a flat advanced controller
// (shuffle/repeat · transport · heart) over a thin progress bar, and a vertical
// volume slider pinned to the left edge.

// Signature accent used by the reference for progress/volume fills.
const _fill = Color(0xFFEEEEEE);
// Footprint reserved on the left for the pinned volume slider.
const _volumeGutter = 72.0;

// The three distinct Now Playing layouts, chosen by the window's aspect ratio.
// - landscape: wide windows — the beautifulfullscreen reference (cover left,
//   details filling the whole remaining width).
// - square:    ~1:1 windows — cover centered on top, details beneath.
// - portrait:  tall windows — the phone layout, designed on its own terms.
enum _NpMode { landscape, square, portrait }

class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen> {
  // How long the pointer/touch must stay idle before the header fades out and
  // the cursor is hidden.
  static const _idleDelay = Duration(seconds: 3);

  // Whether the UI is "active" (recent pointer activity). While inactive the
  // header fades away (landscape only) and the mouse cursor is hidden.
  bool _uiActive = true;
  Timer? _idleTimer;
  Timer? _lyricsIdleTimer;
  ({int? trackId, int seconds})? _lyricsIdle;
  int? _lyricsTrackId;
  int _lyricsRequest = 0;
  bool? _lyricsVisibility;
  bool _lyricsFailed = false;
  ({int trackId, String label})? _lyricsEdit;
  bool _restoreBrowserMenu = false;
  List<LyricLine>? _lyrics;
  LyricsSource? _lyricsSource;
  bool _lyricsDisabled = false;
  ({int trackId, int offsetMs})? _lyricsTimingPreview;

  // Whether this screen has finished opening. Until then the cover is still
  // flying in from the mini player; switching to the lyrics layout would take
  // its destination away and make it vanish mid-flight.
  bool _entered = false;
  Animation<double>? _routeAnimation;

  void _onRouteStatus(AnimationStatus status) {
    if (!_entered && status.isCompleted && mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (animation == _routeAnimation) return;
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _routeAnimation = animation?..addStatusListener(_onRouteStatus);
  }

  Future<void> _loadLyrics(ApiClient api, int? trackId) async {
    final request = ++_lyricsRequest;
    if (trackId == null) return;
    List<LyricLine> lines;
    LyricsSource? source;
    var disabled = false;
    var failed = false;
    try {
      final data =
          await api.lyrics(trackId).timeout(const Duration(seconds: 10));
      source = data.source;
      disabled = data.disabled;
      lines = parseLyrics(
          synced: data.synced, plain: data.plain, lyricsfile: data.lyricsfile);
    } catch (_) {
      lines = [];
      failed = true;
    }
    if (!mounted || request != _lyricsRequest || _lyricsTrackId != trackId)
      return;
    setState(() {
      _lyrics = lines;
      _lyricsSource = source;
      _lyricsDisabled = disabled;
      _lyricsFailed = failed;
    });
  }

  bool get _hasLyrics => _lyrics?.isNotEmpty ?? false;
  bool get _hasTimedLyrics =>
      _lyrics?.any((line) => line.text.isNotEmpty && line.position != null) ??
      false;

  bool get _showLyrics =>
      _lyricsVisibility ?? context.read<SettingsService>().showLyricsByDefault;

  void _toggleLyrics() => setState(() => _lyricsVisibility = !_showLyrics);

  void _refreshLyrics(ApiClient api, Track track) {
    if (_lyricsTrackId != track.id) return;
    setState(() {
      _lyrics = null;
      _lyricsSource = null;
      _lyricsDisabled = false;
      _lyricsFailed = false;
    });
    unawaited(_loadLyrics(api, track.id));
  }

  Future<void> _adjustLyricsTiming(ApiClient api, Track track) async {
    if (_lyricsTrackId != track.id || !_hasTimedLyrics) return;

    final settings = context.read<SettingsService>();
    final server = api.baseUrl;
    final initial = settings.lyricsOffsetMs(server, track.id);
    setState(() => _lyricsVisibility = true);
    final offsetMs = await showLyricsTimingSheet(
      context,
      initialOffsetMs: initial,
      onPreview: (value) {
        if (mounted && _lyricsTrackId == track.id) {
          setState(() =>
              _lyricsTimingPreview = (trackId: track.id, offsetMs: value));
        }
      },
    );
    if (offsetMs != null && offsetMs != initial) {
      await settings.setLyricsOffsetMs(server, track.id, offsetMs);
    }
    if (mounted) setState(() => _lyricsTimingPreview = null);
  }

  Future<void> _showLyricsMenu(ApiClient api, Track track) async {
    final busy = _lyricsEdit != null;
    final disabled = _lyricsDisabled;
    final settings = context.read<SettingsService>();
    final status = _lyricsEdit?.label ??
        (disabled
            ? 'Lyrics removed'
            : _lyricsFailed
                ? 'Could not load lyrics'
                : _lyrics == null
                    ? 'Looking up lyrics…'
                    : _hasLyrics
                        ? 'Lyrics'
                        : 'No lyrics available');
    await showAppSheet<void>(
      context,
      header: ListTile(title: Text(status), subtitle: Text(track.title)),
      children: (sheetContext) => [
        if (_hasLyrics)
          ListTile(
            leading: Icon(
                _showLyrics ? Icons.album_outlined : Icons.lyrics_outlined),
            title: Text(_showLyrics ? 'Show album cover' : 'Show lyrics'),
            onTap: () {
              Navigator.pop(sheetContext);
              _toggleLyrics();
            },
          ),
        if (_hasTimedLyrics)
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Lyrics timing'),
            onTap: () {
              Navigator.pop(sheetContext);
              unawaited(_adjustLyricsTiming(api, track));
            },
          ),
        if (_hasLyrics)
          SwitchListTile(
            title: const Text('Furigana (ruby)'),
            value: settings.showLyricFurigana,
            onChanged: (value) {
              Navigator.pop(sheetContext);
              unawaited(settings.update(showLyricFurigana: value));
            },
          ),
        if (api.mayEditLyrics) ...[
          ListTile(
            leading: const Icon(Icons.upload_file),
            title: const Text('Import LRC file'),
            enabled: !busy,
            onTap: busy
                ? null
                : () {
                    Navigator.pop(sheetContext);
                    unawaited(_importLyrics(api, track));
                  },
          ),
          ListTile(
            leading: const Icon(Icons.manage_search),
            title: const Text('Find lyrics online'),
            enabled: !busy,
            onTap: busy
                ? null
                : () {
                    Navigator.pop(sheetContext);
                    unawaited(_matchLyrics(api, track));
                  },
          ),
        ],
        if (api.mayEditLyrics && (_hasLyrics || disabled))
          ListTile(
            leading: Icon(disabled ? Icons.refresh : Icons.delete_outline),
            title:
                Text(disabled ? 'Restore automatic lyrics' : 'Delete lyrics'),
            enabled: !busy,
            onTap: busy
                ? null
                : () {
                    Navigator.pop(sheetContext);
                    if (disabled) {
                      unawaited(_restoreLyrics(api, track));
                    } else {
                      unawaited(_deleteLyrics(api, track));
                    }
                  },
          ),
        if (_lyricsFailed)
          ListTile(
            leading: const Icon(Icons.refresh),
            title: const Text('Retry lookup'),
            onTap: () {
              Navigator.pop(sheetContext);
              _refreshLyrics(api, track);
            },
          ),
      ],
    );
  }

  Future<void> _importLyrics(ApiClient api, Track track) async {
    try {
      final file = await openFile(acceptedTypeGroups: const [
        XTypeGroup(
          label: 'LRC lyrics',
          extensions: ['lrc'],
          mimeTypes: ['text/*', 'application/octet-stream'],
          uniformTypeIdentifiers: ['public.data'],
        ),
      ]);
      if (file == null || !mounted) return;
      if (!file.name.toLowerCase().endsWith('.lrc') ||
          await file.length() > 256 * 1024) {
        throw const FormatException('Choose an LRC file up to 256 KB.');
      }
      final lrc = utf8.decode(await file.readAsBytes());
      if (lrc.contains('\u0000') ||
          !parseLyrics(synced: lrc)
              .any((line) => line.position != null && line.text.isNotEmpty)) {
        throw const FormatException('The LRC file needs timestamped lyrics.');
      }
      if (mounted) await _saveLyrics(api, track, lrc: lrc);
    } on FormatException catch (error) {
      _lyricsMessage(error.message);
    } catch (_) {
      _lyricsMessage('Could not open the LRC file.');
    }
  }

  Future<void> _matchLyrics(ApiClient api, Track track) async {
    final id = await showDialog<int>(
      context: context,
      builder: (_) => LyricsSearchDialog(api: api, track: track),
    );
    if (mounted && id != null) await _saveLyrics(api, track, lrclibId: id);
  }

  Future<void> _saveLyrics(ApiClient api, Track track,
          {String? lrc, int? lrclibId}) =>
      _editLyrics(
        track,
        label: 'Saving lyrics…',
        request: () => api.saveLyrics(track.id, lrc: lrc, lrclibId: lrclibId),
        success: 'Lyrics saved for ${track.title}.',
        failure: 'Could not save lyrics for ${track.title}.',
      );

  Future<void> _deleteLyrics(ApiClient api, Track track) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Delete lyrics?'),
        content: Text(
            'Remove lyrics for ${track.title} and stop automatic lookup for this track.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _editLyrics(
      track,
      label: 'Deleting lyrics…',
      request: () async {
        await api.deleteLyrics(track.id);
        return (
          synced: null,
          plain: null,
          lyricsfile: null,
          source: null,
          disabled: true
        );
      },
      success: 'Lyrics deleted for ${track.title}.',
      failure: 'Could not delete lyrics for ${track.title}.',
    );
  }

  Future<void> _restoreLyrics(ApiClient api, Track track) => _editLyrics(
        track,
        label: 'Restoring automatic lyrics…',
        request: () async {
          await api.restoreAutomaticLyrics(track.id);
          return null;
        },
        success: 'Automatic lyrics enabled for ${track.title}.',
        failure: 'Could not restore automatic lyrics for ${track.title}.',
      );

  Future<void> _editLyrics(
    Track track, {
    required String label,
    required Future<LyricsData?> Function() request,
    required String success,
    required String failure,
  }) async {
    if (_lyricsEdit != null) return;
    setState(() => _lyricsEdit = (trackId: track.id, label: label));
    try {
      final data = await request().timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (_lyricsTrackId == track.id) {
        if (data == null) {
          _refreshLyrics(context.read<ApiClient>(), track);
        } else {
          _lyricsRequest++;
          setState(() {
            _lyrics = parseLyrics(
                synced: data.synced,
                plain: data.plain,
                lyricsfile: data.lyricsfile);
            _lyricsSource = data.source;
            _lyricsDisabled = data.disabled;
            _lyricsFailed = false;
            _lyricsVisibility = true;
          });
        }
      }
      _lyricsMessage(success);
    } catch (_) {
      _lyricsMessage(failure);
    } finally {
      if (mounted) setState(() => _lyricsEdit = null);
    }
  }

  void _lyricsMessage(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  void initState() {
    super.initState();
    if (kIsWeb && BrowserContextMenu.enabled) {
      _restoreBrowserMenu = true;
      unawaited(BrowserContextMenu.disableContextMenu());
    }
    // Hide the status/navigation bars (and any OS taskbar) for a fullscreen
    // player; swiping brings them back temporarily (immersiveSticky).
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // Arm the idle countdown so things hide even without a first interaction.
    _armIdleTimer();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _lyricsIdleTimer?.cancel();
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    if (_restoreBrowserMenu) unawaited(BrowserContextMenu.enableContextMenu());
    // Restore the app's normal edge-to-edge chrome on the way out.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _armIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleDelay, () {
      if (mounted && _uiActive) setState(() => _uiActive = false);
    });
  }

  // Any pointer movement, hover, or touch: reveal the UI and restart the clock.
  void _onActivity() {
    if (!_uiActive) setState(() => _uiActive = true);
    _armIdleTimer();
    _armLyricsIdleTimer();
  }

  void _armLyricsIdleTimer() {
    _lyricsIdleTimer?.cancel();
    final seconds = _lyricsIdle?.seconds ?? 0;
    if (seconds == 0) return;
    _lyricsIdleTimer = Timer(Duration(seconds: seconds), () {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        setState(() => _lyricsVisibility = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final remote = context.watch<RemoteService>();
    final track = player.currentTrack;
    final api = context.read<ApiClient>();

    if (_lyricsTrackId != track?.id) {
      _lyricsTrackId = track?.id;
      _lyrics = null;
      _lyricsSource = null;
      _lyricsDisabled = false;
      _lyricsFailed = false;
      unawaited(_loadLyrics(api, track?.id));
    }
    final savedOffsetMs = context.select<SettingsService, int>(
      (settings) =>
          track == null ? 0 : settings.lyricsOffsetMs(api.baseUrl, track.id),
    );
    final preview = _lyricsTimingPreview;
    final offsetMs = preview != null && preview.trackId == track?.id
        ? preview.offsetMs
        : savedOffsetMs;
    final viewing = context.select<SettingsService, ({bool show, int delay})>(
      (settings) => (
        show: settings.showLyricsByDefault,
        delay: settings.lyricsFullscreenDelay
      ),
    );
    // While the hero flight is being measured the route is offstage and claims
    // to be complete. Once entered it stays so, also while closing again.
    final route = ModalRoute.of(context);
    _entered = _entered ||
        route == null ||
        !route.offstage && (route.animation?.isCompleted ?? true);
    final lyricsVisible =
        _entered && (_lyricsVisibility ?? viewing.show) && _hasLyrics;
    final canOpenLyrics = _hasLyrics &&
        !lyricsVisible &&
        player.isPlaying &&
        ModalRoute.isCurrentOf(context) == true;
    final idle =
        (trackId: track?.id, seconds: canOpenLyrics ? viewing.delay : 0);
    if (_lyricsIdle != idle) {
      _lyricsIdle = idle;
      _armLyricsIdleTimer();
    }
    final waiting = !_lyricsFailed && _lyrics == null;
    final edit = _lyricsEdit;
    final saving = edit != null && edit.trackId == track?.id;

    final size = MediaQuery.of(context).size;
    // System insets (landscape notch / cutout, home indicator, status bar).
    // The background is full-bleed; every overlay positioned in the Stack
    // below must offset by these so nothing lands under the notch.
    final safe = MediaQuery.paddingOf(context);
    final usableWidth = size.width - safe.horizontal;
    final isLandscape = usableWidth > (size.height - safe.vertical) * 1.25;
    final isDesktop = switch (Theme.of(context).platform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows =>
        true,
      _ => false,
    };
    final canSplit = isDesktop && usableWidth >= 900;
    final splitLyrics = lyricsVisible && canSplit;
    // The header only auto-hides in the landscape fullscreen layout; elsewhere
    // it stays put. The cursor hides on inactivity regardless.
    final headerVisible = lyricsVisible || !isLandscape || _uiActive;

    return MouseRegion(
      // Defer to child widgets' cursors while active; hide entirely when idle.
      cursor: _uiActive ? MouseCursor.defer : SystemMouseCursors.none,
      onHover: (_) => _onActivity(),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _onActivity(),
        onPointerMove: (_) => _onActivity(),
        onPointerHover: (_) => _onActivity(),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Blurred cover-art background (blur 30 · brightness ~0.6).
              BlurredBackground(
                imageUrl: track?.coverArtId != null
                    ? api.coverUrl(track!.coverArtId, size: 64)
                    : null,
                darken: 0.4,
              ),

              // Main content.
              SafeArea(
                child: track == null
                    ? const Center(
                        child: Text('Nothing playing',
                            style: TextStyle(color: Colors.white70)))
                    : LayoutBuilder(
                        builder: (context, c) {
                          final ratio = c.maxWidth / c.maxHeight;
                          final onCoverTap = _hasLyrics ? _toggleLyrics : null;
                          final Widget cover;
                          if (ratio > 1.25) {
                            cover = _HorizontalLayout(
                                track: track, api: api, onCoverTap: onCoverTap);
                          } else if (ratio < 0.85) {
                            cover = _VerticalLayout(
                                track: track, api: api, onCoverTap: onCoverTap);
                          } else {
                            cover = _SquareLayout(
                                track: track, api: api, onCoverTap: onCoverTap);
                          }
                          return MorphStage(
                            key: ValueKey(track.id),
                            showSecond: lyricsVisible,
                            first: cover,
                            second: !_hasLyrics
                                ? null
                                : _LyricsLayout(
                                    track: track,
                                    api: api,
                                    lines: _lyrics!,
                                    source: _lyricsSource,
                                    offsetMs: offsetMs,
                                    split: canSplit,
                                    centerY: size.height / 2 - safe.top,
                                    safeBottom: safe.bottom,
                                    onCoverTap: _toggleLyrics,
                                    onLyricsMenu: () =>
                                        _showLyricsMenu(api, track),
                                  ),
                          );
                        },
                      ),
              ),

              // Pin volume next to the horizontal player, including when it
              // occupies the left half of the desktop lyrics layout.
              if (track != null &&
                  (splitLyrics || isLandscape && !lyricsVisible))
                // Offset by the safe insets so the slider stays clear of a
                // left-side notch and sits in the same safe band (and the
                // same _volumeGutter) as the SafeArea'd main content.
                Positioned(
                  left: safe.left + 14,
                  top: safe.top,
                  bottom: safe.bottom,
                  child: const Center(child: _VolumeSlider()),
                ),

              // Top bar (back + queue/devices) — kept for in-app navigation.
              // Fades out on inactivity in landscape; taps/moves bring it back.
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: !headerVisible,
                  child: AnimatedOpacity(
                    opacity: headerVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 300),
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          children: [
                            IconButton(
                              icon: const Icon(Icons.keyboard_arrow_down,
                                  color: Colors.white, size: 28),
                              onPressed: () => Navigator.pop(context),
                            ),
                            if (remote.isRemote)
                              Chip(
                                avatar: const Icon(Icons.speaker_group,
                                    size: 14, color: Colors.white70),
                                label: Text(remote.activeDeviceName,
                                    style: const TextStyle(
                                        color: Colors.white70, fontSize: 12)),
                                backgroundColor: Colors.white12,
                                side: BorderSide.none,
                              ),
                            const Spacer(),
                            if (track != null)
                              GestureDetector(
                                onLongPress: () => _showLyricsMenu(api, track),
                                onSecondaryTap: () =>
                                    _showLyricsMenu(api, track),
                                child: Tooltip(
                                  triggerMode: TooltipTriggerMode.manual,
                                  message: saving
                                      ? edit.label
                                      : waiting
                                          ? 'Looking up lyrics…'
                                          : _lyricsFailed
                                              ? 'Could not load lyrics'
                                              : _lyricsDisabled
                                                  ? 'Lyrics removed'
                                                  : !_hasLyrics
                                                      ? 'No lyrics available'
                                                      : lyricsVisible
                                                          ? 'Hide lyrics'
                                                          : 'Show lyrics',
                                  child: IconButton(
                                    onPressed: saving || waiting
                                        ? null
                                        : _hasLyrics
                                            ? _toggleLyrics
                                            : () => _showLyricsMenu(api, track),
                                    icon: saving || waiting
                                        ? const SizedBox.square(
                                            dimension: 19,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white60,
                                            ))
                                        : Icon(
                                            lyricsVisible
                                                ? Icons.lyrics
                                                : _hasLyrics
                                                    ? Icons.lyrics_outlined
                                                    : Icons
                                                        .speaker_notes_off_outlined,
                                            color: lyricsVisible
                                                ? Colors.white
                                                : _hasLyrics
                                                    ? Colors.white70
                                                    : Colors.white38,
                                          ),
                                  ),
                                ),
                              ),
                            if (track != null)
                              IconButton(
                                icon: const Icon(Icons.playlist_add,
                                    color: Colors.white70),
                                onPressed: () =>
                                    addToPlaylistFlow(context, track),
                              ),
                            IconButton(
                              icon: const Icon(Icons.playlist_play,
                                  color: Colors.white70),
                              onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                      builder: (_) => const QueueScreen())),
                            ),
                            IconButton(
                              icon: const Icon(Icons.devices_outlined,
                                  color: Colors.white70),
                              onPressed: () => showDevicePicker(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // Up Next preview (reference's next-music layer).
              if (!lyricsVisible)
                Positioned(
                  top: safe.top + 56,
                  right: safe.right + 16,
                  child: _UpNextPreview(api: api),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LyricsLayout extends StatelessWidget {
  const _LyricsLayout({
    required this.track,
    required this.api,
    required this.lines,
    required this.source,
    required this.offsetMs,
    required this.split,
    required this.centerY,
    required this.safeBottom,
    required this.onCoverTap,
    required this.onLyricsMenu,
  });

  final Track track;
  final ApiClient api;
  final List<LyricLine> lines;
  final LyricsSource? source;
  final int offsetMs;
  final bool split;
  final double centerY;
  // Bottom inset already applied by the surrounding SafeArea.
  final double safeBottom;
  final VoidCallback onCoverTap;
  final VoidCallback onLyricsMenu;

  @override
  Widget build(BuildContext context) {
    final presentation = context.select<
        SettingsService,
        ({
          double fontScale,
          double lineSpacing,
          int contextLines,
          bool estimate,
          bool showFurigana,
          String pronunciation,
          String translation
        })>(
      (settings) => (
        fontScale: settings.lyricsFontScale,
        lineSpacing: settings.lyricsLineSpacing,
        contextLines: settings.lyricsContextLines,
        estimate: settings.estimateLyricTiming,
        showFurigana: settings.showLyricFurigana,
        pronunciation: settings.lyricsPronunciation,
        translation: settings.lyricsTranslation
      ),
    );
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final height = constraints.maxHeight;
      const headerSpace = 48.0;
      final lyrics = MorphFade(
          child: LyricsView(
        key: ObjectKey(lines),
        lines: lines,
        source: source,
        offsetMs: offsetMs,
        onMenu: onLyricsMenu,
        api: api,
        fontScale: presentation.fontScale,
        lineSpacing: presentation.lineSpacing,
        centerY: centerY - headerSpace,
        contextLines: presentation.contextLines,
        estimateTiming: presentation.estimate,
        showFurigana: presentation.showFurigana,
        pronunciation: presentation.pronunciation,
        translation: presentation.translation,
      ));
      if (split) {
        final inset = (width * 0.025).clamp(16.0, 40.0);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _HorizontalLayout(
                track: track,
                api: api,
                onCoverTap: onCoverTap,
                withLyrics: true,
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(inset, headerSpace, inset, 16),
                child: lyrics,
              ),
            ),
          ],
        );
      }

      final wide = width >= 700 || (width >= 480 && width > height * 1.25);
      final padding = (width * 0.045).clamp(12.0, wide ? 56.0 : 28.0);
      // Immersive mode reports no bottom inset on Android, so keep the controls
      // off the screen edge ourselves; a home indicator counts towards the gap.
      final bottom = wide
          ? 16.0
          : math.max(10.0, (height * 0.05).clamp(10.0, 44.0) - safeBottom);
      return Padding(
        padding: EdgeInsets.fromLTRB(padding, headerSpace, padding, bottom),
        child: Flex(
          direction: wide ? Axis.horizontal : Axis.vertical,
          children: [
            if (wide) ...[
              Expanded(
                flex: 4,
                child: LayoutBuilder(builder: (context, pane) {
                  final scale = (pane.maxHeight / 420).clamp(0.4, 1.0);
                  final cover =
                      math.min(pane.maxWidth * 0.82, pane.maxHeight * 0.51);
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Leave room for the title and both rows of playback controls.
                      Flexible(
                        child: LayoutBuilder(builder: (context, art) {
                          return _CoverArt(
                            track: track,
                            api: api,
                            size: math.min(cover, art.maxHeight),
                            onTap: onCoverTap,
                            tapLabel: 'Enlarge album cover',
                          );
                        }),
                      ),
                      SizedBox(height: 16 * scale),
                      _TrackInfo(
                          track: track,
                          mode: _NpMode.square,
                          centered: true,
                          scale: scale),
                      SizedBox(height: 10 * scale),
                      _Controller(
                        track: track,
                        centered: true,
                        scale: math
                            .min(pane.maxWidth / 365, pane.maxHeight / 320)
                            .clamp(0.48, 1.0),
                      ),
                    ],
                  );
                }),
              ),
              SizedBox(width: padding),
              Expanded(flex: 6, child: lyrics),
            ] else ...[
              Expanded(child: lyrics),
              const SizedBox(height: 8),
              Row(
                children: [
                  _CoverArt(
                      track: track,
                      api: api,
                      size: 48,
                      onTap: onCoverTap,
                      tapLabel: "Enlarge album cover"),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _TrackInfo(
                      track: track,
                      mode: _NpMode.portrait,
                      centered: false,
                      scale: 0.50,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _Controller(
                track: track,
                centered: true,
                scale: ((width - padding * 2) / 365).clamp(0.48, 1.0),
              ),
            ],
          ],
        ),
      );
    });
  }
}

// Everything sizes off the window itself (both dimensions), never fixed pixels.
// Scale is the window measured against a reference layout, so a small window —
// even a wide-but-short 16:9 one — shrinks type/cover/controls together and the
// title keeps its room instead of getting clipped.
// Capped at 1.0 so large displays don't blow type/controls up past the
// reference size — only smaller windows scale down.
double _scaleFrom(double w, double h, double refW, double refH) =>
    math.min(w / refW, h / refH).clamp(0.4, 1.0).toDouble();

// Landscape: cover on the left, details filling the whole remaining width on
// the right — a faithful clone of the beautifulfullscreen horizontal layout.
// The details column is Expanded (not width-capped) so the title spans every
// pixel left of the right edge. Volume stays as the left vertical slider.
class _HorizontalLayout extends StatelessWidget {
  final Track track;
  final ApiClient api;
  final VoidCallback? onCoverTap;
  final bool withLyrics;
  const _HorizontalLayout({
    required this.track,
    required this.api,
    this.onCoverTap,
    this.withLyrics = false,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth - _volumeGutter;
        final scale = _scaleFrom(w, c.maxHeight, 1200, 720);
        // Cover tracks the window (no fixed width): a fraction of height, but
        // never so wide it starves the title of horizontal room. Bounded to the
        // reference's ~340px so it doesn't dominate large displays.
        final coverSize =
            math.min(c.maxHeight * 0.5, w * 0.34).clamp(96.0, 340.0).toDouble();
        final gap = 44 * scale;
        final rightPadding = 48 * scale;
        final detailsScale = withLyrics
            ? _scaleFrom(
                w - coverSize - gap - rightPadding, c.maxHeight, 420, 480)
            : scale;
        return Padding(
          // Symmetric vertical padding so the content stays truly centered
          // whether or not the (overlaid, auto-hiding) header is showing.
          padding: EdgeInsets.only(
              left: _volumeGutter, right: rightPadding, top: 16, bottom: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _CoverArt(
                  track: track,
                  api: api,
                  size: coverSize,
                  onTap: onCoverTap,
                  tapLabel: withLyrics ? 'Enlarge album cover' : 'Show lyrics'),
              SizedBox(width: gap),
              // Fill the entire remaining width — the title stretches across it.
              Expanded(
                child: _Details(
                    track: track,
                    mode: _NpMode.landscape,
                    centered: false,
                    scale: detailsScale),
              ),
            ],
          ),
        );
      },
    );
  }
}

// Square (~1:1): everything centered — cover on top, details beneath.
class _SquareLayout extends StatelessWidget {
  final Track track;
  final ApiClient api;
  final VoidCallback? onCoverTap;
  const _SquareLayout(
      {required this.track, required this.api, this.onCoverTap});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final scale = _scaleFrom(c.maxWidth, c.maxHeight, 640, 640);
        final coverSize = math
            .min(c.maxWidth * 0.52, c.maxHeight * 0.44)
            .clamp(96.0, 560.0)
            .toDouble();
        return Padding(
          padding: EdgeInsets.symmetric(
              horizontal: 24 * scale, vertical: kToolbarHeight * 0.5),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _CoverArt(
                  track: track,
                  api: api,
                  size: coverSize,
                  onTap: onCoverTap,
                  tapLabel: 'Show lyrics'),
              SizedBox(height: 28 * scale),
              _Details(
                  track: track,
                  mode: _NpMode.square,
                  centered: true,
                  scale: scale),
            ],
          ),
        );
      },
    );
  }
}

// Portrait (phone): a big near-full-width cover centered above the details, the
// whole block vertically centered.
class _VerticalLayout extends StatelessWidget {
  final Track track;
  final ApiClient api;
  final VoidCallback? onCoverTap;
  const _VerticalLayout(
      {required this.track, required this.api, this.onCoverTap});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final scale = _scaleFrom(c.maxWidth, c.maxHeight, 420, 820);
        final coverSize = math
            .min(c.maxWidth * 0.86, c.maxHeight * 0.46)
            .clamp(96.0, 560.0)
            .toDouble();
        return Padding(
          // Symmetric vertical padding keeps the centered block truly centered
          // regardless of the overlaid header.
          padding: EdgeInsets.symmetric(horizontal: 24 * scale, vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Spacer(),
              _CoverArt(
                  track: track,
                  api: api,
                  size: coverSize,
                  onTap: onCoverTap,
                  tapLabel: 'Show lyrics'),
              SizedBox(height: 36 * scale),
              _Details(
                  track: track,
                  mode: _NpMode.portrait,
                  centered: true,
                  scale: scale),
              const Spacer(),
            ],
          ),
        );
      },
    );
  }
}

// Title + artist, then the controller. (Volume lives in the left vertical
// slider in landscape only; square/portrait have no volume control here.)
class _Details extends StatelessWidget {
  final Track track;
  final _NpMode mode;
  final bool centered;
  final double scale;
  const _Details({
    required this.track,
    required this.mode,
    required this.centered,
    required this.scale,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        _TrackInfo(track: track, mode: mode, centered: centered, scale: scale),
        SizedBox(height: 18 * scale),
        _Controller(track: track, centered: centered, scale: scale),
      ],
    );
  }
}

class _CoverArt extends StatelessWidget {
  final Track track;
  final ApiClient api;
  final double size;
  final VoidCallback? onTap;
  final String? tapLabel;

  const _CoverArt({
    required this.track,
    required this.api,
    required this.size,
    this.onTap,
    this.tapLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Morph.builder(tag: 'cover', builder: _build);
  }

  // [morph] is the scale applied while moving between layouts; dividing by it
  // keeps the corners and the shadow the same size on screen.
  Widget _build(BuildContext context, double morph) {
    final radius = BorderRadius.circular(16 / morph);
    Widget cover = AnimatedSwitcher(
      duration: const Duration(milliseconds: 500),
      child: Container(
        key: ValueKey(track.coverArtId),
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: radius,
          // Soft down-right drop shadow (reference's blurred shadow layer).
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.8),
              blurRadius: 24 / morph,
              offset: const Offset(6, 14) / morph,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: track.coverArtId != null
              ? CoverImage(
                  imageUrl: api.coverUrl(track.coverArtId, size: 512),
                )
              : Container(
                  color: Colors.white10,
                  child: Icon(Icons.music_note,
                      size: math.min(size * 0.45, 96), color: Colors.white24),
                ),
        ),
      ),
    );
    if (onTap != null) {
      cover = Tooltip(
        message: tapLabel!,
        child: Semantics(
          button: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(16),
              child: cover,
            ),
          ),
        ),
      );
    }
    return Hero(tag: 'now-playing-cover', child: cover);
  }
}

// Big black-weight title (scaled by length, like the reference) + artist row
// prefixed with a person glyph.
class _TrackInfo extends StatelessWidget {
  final Track track;
  final _NpMode mode;
  final bool centered;
  final double scale;
  const _TrackInfo({
    required this.track,
    required this.mode,
    required this.centered,
    required this.scale,
  });

  // Length-based font tiers, mirroring the reference's approach but tuned per
  // layout: the shorter the title, the bigger it gets.
  double _titleSize(int len) {
    late final List<double> t;
    switch (mode) {
      case _NpMode.landscape:
        t = const [54.0, 46.0, 40.0, 34.0];
        break;
      case _NpMode.square:
        t = const [52.0, 44.0, 38.0, 32.0];
        break;
      case _NpMode.portrait:
        t = const [42.0, 36.0, 31.0, 27.0];
        break;
    }
    if (len > 45) return t[3];
    if (len > 35) return t[2];
    if (len > 28) return t[1];
    return t[0];
  }

  @override
  Widget build(BuildContext context) {
    final titleSize = _titleSize(track.title.length) * scale;
    final artistSize = (titleSize * 0.42).clamp(13.0, 30.0);
    final artist = track.artist?.trim() ?? '';
    final hasArtist = artist.isNotEmpty;
    final titleStyle = TextStyle(
      color: Colors.white,
      fontSize: titleSize,
      fontWeight: FontWeight.w900,
      height: 1.0,
    );
    final titleWidth = TextPainter.computeWidth(
      text: TextSpan(
          text: track.title,
          style: DefaultTextStyle.of(context).style.merge(titleStyle)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    return Column(
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Full title spanning the entire available width, scrolled horizontally
        // (marquee) when too long to fit instead of being clipped.
        SizedBox(
          width: double.infinity,
          child: Morph.text(
            tag: 'title',
            textWidth: titleWidth,
            centered: centered,
            child: MarqueeText(
              track.title,
              velocity: 30,
              textAlign: centered ? TextAlign.center : TextAlign.left,
              style: titleStyle,
            ),
          ),
        ),
        // Only show the artist row when there's an artist.
        if (hasArtist) ...[
          SizedBox(height: 8 * scale),
          Morph(
            tag: 'artist',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment:
                  centered ? MainAxisAlignment.center : MainAxisAlignment.start,
              children: [
                Icon(Icons.person, color: Colors.white70, size: artistSize),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: centered ? TextAlign.center : TextAlign.start,
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: artistSize,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

String _fmt(Duration d) {
  final m = d.inMinutes.remainder(60).toString();
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$m:$s';
}

// Advanced controller: [shuffle · repeat] | [prev · play · next] | [heart],
// with the progress bar beneath. Constrained to ~420px like the reference.
class _Controller extends StatelessWidget {
  final Track track;
  final bool centered;
  final double scale;
  const _Controller(
      {required this.track, required this.centered, this.scale = 1.0});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final favs = context.watch<FavoritesService>();
    final liked = favs.isLiked(track.id);
    final showBuffer = context.watch<SettingsService>().showLoadingIndicator &&
        player.isBuffering;

    final repeatActive = player.loopMode != LoopMode.off;
    final repeatIcon = player.loopMode == LoopMode.one
        ? Icons.repeat_one_rounded
        : Icons.repeat_rounded;

    // The play button footprint (_FlatIcon = icon + 6px padding all around). The
    // buffering spinner uses the exact same box so the controls don't shrink /
    // jump when the loading indicator flickers on and off.
    final playSize = 46 * scale;
    final playBox = playSize + 12;
    final playPause = showBuffer
        ? SizedBox(
            width: playBox,
            height: playBox,
            child: Center(
              child: SizedBox(
                width: playSize * 0.72,
                height: playSize * 0.72,
                child: const CircularProgressIndicator(
                    strokeWidth: 2.5, color: Colors.white),
              ),
            ),
          )
        : _FlatIcon(
            icon: player.isPlaying
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
            size: playSize,
            onTap: player.togglePlay,
          );

    final controls = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: 420 * scale),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Morph(
              tag: 'transport',
              child: Row(
                children: [
                  // Left: shuffle + repeat (with the reference's active dot).
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ToggleIcon(
                            icon: Icons.shuffle_rounded,
                            active: player.shuffleEnabled,
                            size: 24 * scale,
                            onTap: player.toggleShuffle,
                          ),
                          _ToggleIcon(
                            icon: repeatIcon,
                            active: repeatActive,
                            size: 24 * scale,
                            onTap: player.cycleLoop,
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Center: transport.
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _FlatIcon(
                          icon: Icons.skip_previous_rounded,
                          size: 34 * scale,
                          onTap: player.previous),
                      const SizedBox(width: 6),
                      playPause,
                      const SizedBox(width: 6),
                      _FlatIcon(
                          icon: Icons.skip_next_rounded,
                          size: 34 * scale,
                          onTap: player.next),
                    ],
                  ),
                  // Right: heart.
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _FlatIcon(
                          icon: liked ? Icons.favorite : Icons.favorite_border,
                          size: 24 * scale,
                          color: liked ? Colors.redAccent : Colors.white,
                          onTap: () => favs.toggle(track.id),
                        ),
                      ],
                    ),
                  ),
                ],
              )),
          SizedBox(height: 12 * scale),
          const Morph(tag: 'progress', child: _ProgressBar()),
        ],
      ),
    );

    // Centered layouts center the (max-width-capped) controller; landscape
    // keeps it flush to the left of the details column.
    return Align(
      alignment: centered ? Alignment.center : Alignment.centerLeft,
      child: controls,
    );
  }
}

// Flat, borderless icon button (reference uses transparent currentColor icons).
class _FlatIcon extends StatelessWidget {
  final IconData icon;
  final double size;
  final Color color;
  final VoidCallback onTap;
  const _FlatIcon({
    required this.icon,
    required this.size,
    required this.onTap,
    this.color = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: size * 0.8,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(icon, size: size, color: color),
      ),
    );
  }
}

// Toggle icon with the reference's under-dot: when active it lifts slightly and
// shows a small dot beneath.
class _ToggleIcon extends StatelessWidget {
  final IconData icon;
  final bool active;
  final double size;
  final VoidCallback onTap;
  const _ToggleIcon(
      {required this.icon,
      required this.active,
      required this.onTap,
      this.size = 24});

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: 22,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSlide(
              offset: active ? const Offset(0, -0.12) : Offset.zero,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              child: Icon(icon,
                  size: size, color: active ? Colors.white : Colors.white38),
            ),
            const SizedBox(height: 2),
            AnimatedOpacity(
              opacity: active ? 1 : 0,
              duration: const Duration(milliseconds: 300),
              child: Container(
                width: 5,
                height: 5,
                decoration: const BoxDecoration(
                    color: Colors.white, shape: BoxShape.circle),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Elapsed | thin bar | duration (reference progressbar).
class _ProgressBar extends StatefulWidget {
  const _ProgressBar();

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  bool _dragging = false;
  double _dragValue = 0;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final pos = player.position;
    final dur = player.duration ?? Duration.zero;
    final maxMs = dur.inMilliseconds.toDouble();
    final progress = maxMs > 0
        ? (_dragging ? _dragValue : pos.inMilliseconds / maxMs).clamp(0.0, 1.0)
        : 0.0;

    return Row(
      children: [
        SizedBox(
          width: 44,
          child: Text(
            _dragging
                ? _fmt(Duration(milliseconds: (_dragValue * maxMs).round()))
                : _fmt(pos),
            style: const TextStyle(color: _fill, fontSize: 12),
          ),
        ),
        Expanded(
          child: SizedBox(
            height: 18,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: maxMs > 0
                      ? (d) => setState(() {
                            _dragging = true;
                            _dragValue =
                                (d.localPosition.dx / width).clamp(0.0, 1.0);
                          })
                      : null,
                  onHorizontalDragUpdate: maxMs > 0
                      ? (d) => setState(() => _dragValue =
                          (d.localPosition.dx / width).clamp(0.0, 1.0))
                      : null,
                  onHorizontalDragEnd: maxMs > 0
                      ? (d) {
                          player.seek(Duration(
                              milliseconds: (_dragValue * maxMs).round()));
                          setState(() => _dragging = false);
                        }
                      : null,
                  onTapUp: maxMs > 0
                      ? (d) {
                          final frac =
                              (d.localPosition.dx / width).clamp(0.0, 1.0);
                          player.seek(
                              Duration(milliseconds: (frac * maxMs).round()));
                        }
                      : null,
                  child: Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        height: 6,
                        child: Stack(
                          children: [
                            Container(
                                color: Colors.white.withValues(alpha: 0.19)),
                            FractionallySizedBox(
                              widthFactor: progress,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: _fill,
                                  boxShadow: [
                                    BoxShadow(
                                      color:
                                          Colors.black.withValues(alpha: 0.8),
                                      blurRadius: 12,
                                      offset: const Offset(4, 0),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          maxMs > 0 ? _fmt(dur) : '--:--',
          style: const TextStyle(color: _fill, fontSize: 12),
        ),
      ],
    );
  }
}

// Vertical volume slider pinned to the left edge (reference VolumeController):
// icon on top, tall thin track filling from the bottom. Controls the active
// target's app-internal volume (local or remote).
class _VolumeSlider extends StatefulWidget {
  const _VolumeSlider();

  @override
  State<_VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends State<_VolumeSlider> {
  static const double _trackHeight = 180;
  double? _dragValue;

  void _setFromLocalY(double dy, PlayerService player, {bool persist = false}) {
    final v = (1 - dy / _trackHeight).clamp(0.0, 1.0);
    setState(() => _dragValue = persist ? null : v);
    player.setVolume(v, persist: persist);
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final value = (_dragValue ?? player.volume).clamp(0.0, 1.0);
    final icon = value <= 0.001
        ? Icons.volume_off_rounded
        : value < 0.5
            ? Icons.volume_down_rounded
            : Icons.volume_up_rounded;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: _fill, size: 24),
        const SizedBox(height: 8),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragUpdate: (d) =>
              _setFromLocalY(d.localPosition.dy, player),
          onVerticalDragEnd: (d) =>
              player.setVolume(value.toDouble(), persist: true),
          onTapDown: (d) =>
              _setFromLocalY(d.localPosition.dy, player, persist: true),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              width: 6,
              height: _trackHeight,
              child: Stack(
                children: [
                  Container(color: Colors.white.withValues(alpha: 0.19)),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      heightFactor: value,
                      widthFactor: 1,
                      child: Container(
                        decoration: BoxDecoration(
                          color: _fill,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.8),
                              blurRadius: 12,
                              offset: const Offset(4, 0),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// Horizontal volume slider used at the bottom of the square/portrait layouts:
// a volume icon followed by a thin track filling from the left. Constrained to
// the same ~420px as the controller so the two line up.
class _UpNextPreview extends StatefulWidget {
  final ApiClient api;
  const _UpNextPreview({required this.api});

  @override
  State<_UpNextPreview> createState() => _UpNextPreviewState();
}

class _UpNextPreviewState extends State<_UpNextPreview> {
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final queue = player.queue;
    final idx = player.currentIndex;
    if (idx == null || idx + 1 >= queue.length) return const SizedBox.shrink();

    final next = queue[idx + 1];
    final dur = player.duration;
    final pos = player.position;
    final show = dur != null &&
        dur.inMilliseconds > 0 &&
        pos.inMilliseconds > dur.inMilliseconds * 0.8;

    final artist = next.artist?.trim() ?? '';
    final subtitle = artist.isEmpty ? next.title : '${next.title} · $artist';
    // Reference has no background box: plain right-aligned text + a small
    // square cover, over the blurred backdrop. Soft shadows keep it legible.
    const shadows = [Shadow(color: Colors.black87, blurRadius: 8)];

    return AnimatedSlide(
      offset: show ? Offset.zero : const Offset(0.6, 0),
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: show ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 500),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Up next',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        height: 1.1,
                        shadows: shadows,
                      )),
                  const SizedBox(height: 3),
                  Text(subtitle,
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        height: 1.1,
                        shadows: shadows,
                      )),
                ],
              ),
            ),
            const SizedBox(width: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                width: 46,
                height: 46,
                child: next.coverArtId != null
                    ? CoverImage(
                        imageUrl:
                            widget.api.coverUrl(next.coverArtId, size: 128),
                      )
                    : Container(
                        color: Colors.white10,
                        child: const Icon(Icons.music_note,
                            size: 22, color: Colors.white24),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
