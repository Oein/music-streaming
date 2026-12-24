import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'api/api_client.dart';
import 'player/player_service.dart';
import 'player/audio_handler.dart';
import 'remote/remote_service.dart';
import 'remote/device_identity.dart';
import 'cache/audio_cache_service.dart';
import 'favorites/favorites_service.dart';
import 'settings/settings_service.dart';
import 'update/sandbox_migration.dart';
import 'update/update_service.dart';
import 'screens/login_screen.dart';
import 'screens/home_screen.dart';
import 'screens/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Custom audio_service handler drives the OS media session/notification and
  // exposes a like button. Mobile/desktop only; on web its init throws and
  // would blank the app, so guard the platforms.
  MusicAudioHandler? audioHandler;
  try {
    final supportsBackground = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS);
    if (supportsBackground) {
      // Time-bound the init: on some Android builds the platform channel can
      // stall indefinitely, which would freeze the app on the launch splash.
      // If it doesn't complete quickly, continue without background audio.
      audioHandler = await AudioService.init(
        builder: () => MusicAudioHandler(),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'com.musicplayer.channel.audio',
          androidNotificationChannelName: 'Music playback',
          androidNotificationOngoing: true,
          androidStopForegroundOnPause: true,
        ),
      ).timeout(const Duration(seconds: 8));
    }
  } catch (e) {
    debugPrint('AudioService init failed or timed out: $e');
  }
  // iOS: use the `playback` AVAudioSession category so audio keeps going with
  // the screen locked / app backgrounded (paired with UIBackgroundModes=audio).
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    } catch (e) {
      debugPrint('AudioSession configure failed: $e');
    }
  }

  await migrateFromMacSandbox();

  final api = ApiClient();
  await api.loadSession();
  DeviceIdentity identity;
  try {
    identity = await DeviceIdentity.load();
  } catch (_) {
    identity = DeviceIdentity('unknown', 'Unknown');
  }
  final remote = RemoteService(api);
  final settings = SettingsService();
  await settings.load();
  final favorites = FavoritesService(api);
  final audioCache = AudioCacheService(api, settings);
  await audioCache.init();

  final updates = UpdateService(settings)..start();

  final player = PlayerService(api, remote, settings, audioCache,
      audioHandler: audioHandler);

  // Wire the notification's like button to favorites, and keep the button's
  // icon in sync with the current track's favorite state.
  if (audioHandler != null) {
    audioHandler.onToggleFavorite = () async {
      final t = player.currentTrack;
      if (t != null) await favorites.toggle(t.id);
    };
    void syncFavorite() {
      final t = player.currentTrack;
      audioHandler!.setFavorite(t != null && favorites.isLiked(t.id));
    }

    player.addListener(syncFavorite);
    favorites.addListener(syncFavorite);
  }

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: api),
        ChangeNotifierProvider.value(value: remote),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: favorites),
        ChangeNotifierProvider.value(value: audioCache),
        ChangeNotifierProvider.value(value: player),
        ChangeNotifierProvider.value(value: updates),
      ],
      child: MusicApp(identity: identity),
    ),
  );
}

class MusicApp extends StatefulWidget {
  final DeviceIdentity identity;
  const MusicApp({super.key, required this.identity});

  @override
  State<MusicApp> createState() => _MusicAppState();
}

class _MusicAppState extends State<MusicApp> {
  static const _settingsChannel = MethodChannel('musicplayer/settings');
  final _navigator = GlobalKey<NavigatorState>();
  bool _wasLoggedIn = false;

  bool get _isMacApp =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  @override
  void initState() {
    super.initState();
    if (_isMacApp) {
      _settingsChannel.setMethodCallHandler((call) async {
        if (call.method != 'openSettings') throw MissingPluginException();
        final navigator = _navigator.currentState;
        if (mounted && navigator != null) {
          SettingsScreen.open(navigator);
        }
      });
    }
    // Android 13+ needs the POST_NOTIFICATIONS runtime permission for the media
    // playback notification/controls to be visible. Ask once after first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        if (!await Permission.notification.isGranted) {
          await Permission.notification.request();
        }
      }
    });
  }

  @override
  void dispose() {
    if (_isMacApp) _settingsChannel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigator,
      title: 'Music',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF4F7CFF),
          brightness: Brightness.dark,
        ),
      ),
      home: Consumer<ApiClient>(
        builder: (context, api, _) {
          // Open the remote hub connection once logged in.
          if (api.isLoggedIn && !_wasLoggedIn) {
            _wasLoggedIn = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              context
                  .read<RemoteService>()
                  .connect(widget.identity.id, widget.identity.name);
              context.read<FavoritesService>().load();
              // Pick unfinished offline downloads back up.
              context.read<AudioCacheService>().resume();
            });
          }
          if (!api.isLoggedIn) _wasLoggedIn = false;
          final content =
              api.isLoggedIn ? const HomeScreen() : const LoginScreen();
          return Focus(
            autofocus: true,
            onKeyEvent: (_, event) {
              const shortcut = SingleActivator(LogicalKeyboardKey.space);
              if (!shortcut.accepts(event, HardwareKeyboard.instance)) {
                return KeyEventResult.ignored;
              }
              // Let Flutter forward Space to text input when an editor has focus.
              final focusedContext =
                  FocusManager.instance.primaryFocus?.context;
              if (focusedContext
                      ?.findAncestorWidgetOfExactType<EditableText>() !=
                  null) {
                return KeyEventResult.ignored;
              }
              final player = context.read<PlayerService>();
              if (player.currentTrack != null) player.togglePlay();
              return KeyEventResult.handled;
            },
            child: content,
          );
        },
      ),
    );
  }
}
