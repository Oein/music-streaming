# Personal Music Streaming

A self-hosted music streaming setup: a Node.js server that indexes music folders
on your computer and streams them, plus a Flutter app for **Android, iOS, macOS,
and Web**.

Features:
- Admin web page to add local folders and scan them into a library
- Supports `ogg`, `wav`, `mp3`, `flac` (and `m4a`); metadata + cover art extracted automatically
- Albums (auto-built from tags) and user playlists (create / reorder / delete)
- HTTP Range streaming with on-demand `ffmpeg` transcoding for formats a client can't play natively
- **Remote playback control** — control playback on another logged-in device (Spotify-Connect style) over a WebSocket hub

## Requirements
- Node.js 20+ and `ffmpeg` on the server machine
- Flutter 3.4+ for the app

## Server

```bash
cd server
npm install
cp .env.example .env          # edit JWT_SECRET, PORT, etc.
npx prisma db push            # create the SQLite database
npx tsx src/scripts/setPassword.ts <username> <password>   # create the admin user
npm run dev                   # start on http://0.0.0.0:4300
```

Open `http://localhost:4300/admin/` on the server machine, log in, add a folder
by its absolute path, and press **Scan**. Albums/tracks appear once the scan finishes.

Under **Users**, administrators can create member accounts. Members sign in
through the music app with their own credentials. Accounts share the music
catalog and lyrics, with separate playlists, likes, listening history, and
remote playback devices. Administrators manage accounts and edit the shared
lyrics. Existing personal data belongs to the original administrator.

Key endpoints (all under `/api`, bearer-token auth):
`auth/login`, `albums`, `albums/:id`, `tracks`, `playlists*`, `stream/:id`
(Range + `?canPlay=` transcode hint), `cover/:id`, `admin/folders`, `admin/scan`.
Real-time control: `GET /ws?token=...`.

### API tokens for lyrics automation

Open `/docs/` on your server for the API guide and `/docs/openapi.json` for the
machine-readable specification.

Sign in at `/admin/`, open **API tokens**, and create a named token. Copy it
when it is shown and store it in your tool's secret settings as
`MUSIC_API_TOKEN`. Use `Authorization: Bearer` over HTTPS. Tokens can read the
library and existing lyrics by default. Enable **Upload or replace lyrics** to
save an LRC, or **Read audio** to fetch the track for aligning timestamps. You
can revoke individual tokens from the same page.

Find the intended recording by song title or artist and use its `id`:

```bash
curl --fail-with-body --get "$MUSIC_URL/api/tracks" \
  -H "Authorization: Bearer $MUSIC_API_TOKEN" \
  --data-urlencode 'q=Song title'
```

Read existing lyrics, then upload a UTF-8 timed LRC if you want to replace them:

```bash
curl --fail-with-body "$MUSIC_URL/api/tracks/123/lyrics" \
  -H "Authorization: Bearer $MUSIC_API_TOKEN"

curl --fail-with-body -X PUT "$MUSIC_URL/api/tracks/123/lyrics" \
  -H "Authorization: Bearer $MUSIC_API_TOKEN" \
  -H 'Content-Type: text/plain; charset=utf-8' \
  --data-binary @song.lrc
```

Set `MUSIC_URL` to the server origin, such as `https://music.example.com`. The
upload accepts up to 256 KiB and also supports JSON with an `lrc` string. The
optional audio permission enables `GET /api/stream/123` with the same Bearer
header and HTTP Range support.

## App

The `app/lib` sources and `pubspec.yaml` are provided. Generate the platform
folders once, then run:

```bash
cd app
flutter create .              # generates android/ ios/ macos/ web/ scaffolding
flutter pub get
flutter run -d chrome         # or: -d macos / an Android or iOS device
```

On first launch, enter the server URL (use your machine's LAN IP for phones,
e.g. `http://192.168.0.10:4300`) and your admin credentials.

### Updates

The app checks this repository's latest GitHub release at launch and every six
hours, and announces a newer version on the home screen, where it stays in the
⋮ menu. **Settings → Updates** checks on demand and turns automatic checks off.

| Platform | What "Update" does |
| --- | --- |
| Android | Downloads `music.apk`, verifies its SHA-256 and opens the system installer |
| macOS | Downloads `MusicPlayer.dmg`, verifies it, replaces the app and restarts it |
| iOS | Opens the release page; the unsigned IPA has to be sideloaded again |
| Web | Compares itself with the deployed build and reloads the page |

The macOS release runs outside the App Sandbox, because a sandboxed app can't
replace itself. Data from 0.4.7 and earlier is moved over on first launch.

### Remote control
Each running app registers as a device on the hub. In **Now Playing**, tap the
devices icon to pick a target: "This device" plays locally; picking another
online device forwards play/pause/seek/skip/queue commands to it and mirrors its
state. Playback state is broadcast so controllers stay in sync.

## Notes
- Transcoded streams (e.g. FLAC → AAC for iOS/Safari) are not seekable via Range;
  natively-supported formats stream the original file with full seek support.
- Format support per platform is declared by the app via the `canPlay` query
  param (see `app/lib/api/api_client.dart`), so only what a client can't decode
  gets transcoded.
