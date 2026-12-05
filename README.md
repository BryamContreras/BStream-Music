# BStream Music

![Flutter 3.47.9](https://img.shields.io/badge/Flutter-3.47.9-02569B?logo=flutter&logoColor=white)
![Platform](https://img.shields.io/badge/platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux%20%7C%20macOS-blue)
![Version](https://img.shields.io/badge/version-1.3.1%2B133-brightgreen)
![Build](https://github.com/BryamContreras/BStream-Music/actions/workflows/desktop-builds.yml/badge.svg?branch=main)
![License](https://img.shields.io/badge/license-BSD--2--Clause-green)

BStream Music is a cross-platform music player and library manager built with Flutter. It lets you search for music, play and download tracks, organize a local library, and manage playlists on Android, iOS, Windows, Linux, and macOS.

Current version: **1.3.1+139**.

> The repository does not store media content. YouTube search, playback, and
> downloads use BStream's self-contained Dart InnerTube pipeline. Supported
> builds neither bundle nor launch an external media resolver. Users are
> responsible for complying with copyright laws and provider terms.

<img width="1221" height="840" alt="{3AC80665-A6EC-436D-9C87-A1413432F0E3}" src="https://github.com/user-attachments/assets/8c918bae-6f84-46fa-8923-24ea68b6f8a4" />

## What's new in 1.3.1

- Added support for external audio source add-ons.
- A 10-band equalizer is now available.
- Support for higher quality audio whenever available.
- Improved and optimized the layouts of the player styles.
- Added the new Spotify Style player.
- Added filtering options in the Local music tab.
- Added support for word-synchronized lyrics when word timing is available.
- Improved the design of the Settings tab.
- Customize playlist artwork with an image from your gallery.

## Main features

### Search, downloads, and library

- Optional YouTube Music account sign-in and bidirectional playlist sync. New
  local playlists are created remotely as private playlists, imported remote
  playlists may contain streaming-only entries, and BStream Favorites maps to
  YouTube Music's **Liked Music** collection. The system playlist “Episodes for
  later” is intentionally excluded.
- Synced playlist playback is download-first: BStream uses a valid local copy
  when available and falls back to streaming the same catalog entry when the
  file is missing or cannot be opened.
- InnerTube search tabs for Songs, Videos, and Albums, with up to 20 results,
  artwork, metadata, and album queues loaded only when selected.
- InnerTube discovery keeps Songs, Videos, Albums, artists, and releases on the
  same Dart transport used by playback.
- Empty Search offers responsive mood and genre cards. Live YouTube Music
  browse targets are preserved exactly, playlist-only shelves are expanded
  into bounded song queues, and curated/search fallbacks keep the view useful
  when the device is offline or the remote layout changes.
- Search text remains available between searches and has an inline clear action.
- Remote song rows in Search and album, playlist, and mix details provide a
  dedicated Play/Pause control and a More menu for Download and Add to
  playlist; tapping the row still opens the full player.
- Remote playback and audio downloads with real-time progress.
- Direct YouTube playback and downloads use a maintained, deterministic Dart
  InnerTube client ladder with page-specific dynamic bootstrap. Solver-dependent
  retries use pinned EJS modules in a headless JavaScript runtime and generate
  Web BotGuard PO tokens only for profiles that require them; degraded fallback
  tokens fail closed and independent EJS/WebPO capability circuit breakers
  advance immediately to tokenless clients. If an active stream loses
  connectivity, BStream
  retries the resolver chain with bounded backoff; navigation cancels obsolete
  attempts. YouTube candidates are deep-probed at or beyond 3 MiB before
  publication, and downloads resume through validated range requests and safe
  `.part` files. Native M4A/AAC, WebM/Opus, and other available audio
  containers remain unconverted; when YouTube exposes only a direct muxed
  fallback, it is preserved as `.mp4` instead of being mislabeled or
  transcoded.
- Optional HTTP audio add-ons and JioSaavn upgrades follow the selected
  streaming profile. Downloads have a separate quality choice.
  YouTube Music remains enabled and starts playback first. A bounded lookup
  checks the recording's title, version, artists and duration before preparing
  a verified higher-bitrate rendition on the existing muted standby deck.
  Promotion retains catalog metadata, queue and position, with a short linear
  transition; missing matches or failed preparation leave YouTube playing.
  Open Settings > Integrations > Audio sources to add an HTTPS service or its
  manifest URL. Data saving opens dedicated pages for each quality choice.
  Desktop has one streaming profile. On mobile, Wi-Fi defaults to High and
  cellular to Standard. Each profile can choose YTMusic, an add-on, or
  JioSaavn. With a chosen add-on, BStream checks its highest verified stereo
  FLAC quality (16 or 24 bits) first. Automatic selection compares eligible
  add-ons by verified sample precision and sample rate, with JioSaavn as an
  optional fallback. With JioSaavn selected, it is the only upgrade source.
  Downloads consider only sources that permit saving tracks. The quality
  capsule reflects the active source.
- High-quality artwork uses one proportional crop policy from search through
  playback and downloaded-library storage.
- SQLite-backed local library.
- Reuse of downloaded tracks to avoid duplicate downloads.
- Filtering, renaming, and deletion of saved tracks.
- The Local music header's More menu provides the same filtering options as
  the library, and local song cards include a dedicated Play/Pause control.
- Playlist creation, renaming, and deletion.
- Tap a saved playlist's cover to keep its random song-artwork mosaic or choose
  a custom image. Gallery photos use the same crop editor as lyric sharing,
  fixed to a square; custom covers follow media-folder moves and ZIP backups.
- Playlist and downloaded-song headers show both song count and total duration.
- Dedicated **Favorites** playlist with accent-colored hearts on favorited
  tracks.
- ZIP backup and restore for the database, audio files, and thumbnails.
- CSV imports recognize BStream, MetroList, Harmony/RiMusic, Soundiiz,
  Exportify, and common title/artist/album/ISRC layouts. They show a preview,
  reuse existing local tracks, and process up to three missing songs
  concurrently only after confirmation while retaining source playlist order.
  Exports offer BStream Music, MetroList, Harmony/RiMusic, and Soundiiz profiles
  and contain metadata, not audio.

### Player

- Play, pause, previous, next, repeat, and shuffle controls.
- Shared Lyrics, Queue, Audio output, and Volume icons keep controls consistent
  across the app. Full-player utility rows adapt their spacing to each style.
  A heart beside the track metadata toggles Favorites, with More options
  beside it.
- Share in the player's More menu sends one canonical HTTPS URL that chat
  applications can recognize: YouTube Music when the track came from the
  InnerTube catalog, otherwise the regular YouTube watch URL. Local-only files
  without a YouTube identity are intentionally not shared.
- Android can also offer BStream when opening public YouTube/YouTube Music
  links. Video links open the player directly; playlist and album links open a
  catalog view with Play and Add to playlist actions. Unsupported or unsafe
  URLs are ignored.
- Lyrics offer three persistent animation styles (Smooth by default),
  Normal/Centered alignment, optional per-script romanization, and a live
  preview in Appearance settings.
- Appearance opens a dedicated gallery with responsive previews of BStream
  Music, Apple Music Style, Classic Vinyl, and Spotify Style. Selecting a style
  applies it immediately. Their controls and artwork adapt to portrait,
  compact landscape, large phones, and desktop windows.
- Crossfade uses coordinated playback decks and supports every whole-second
  duration from 1 through 15 seconds on Android and desktop.
- Android and iOS can conservatively shorten confirmed prolonged silence in streaming
  or downloaded songs without disabling crossfade or treating quiet music as
  empty audio.
- Playback queue synchronized with playlists and the library.
- On mobile, swipe the mini player left for Next or right for Previous; short
  drags return to place without changing the song.
- The desktop mini player opens the queue from any tab. Mobile provides a
  dedicated queue view.
- Change tracks directly from the queue and reorder them with a long press.
- Android keeps a rolling native queue for remote playback, with up to three
  upcoming tracks prepared sequentially so locked-screen transitions do not
  depend on reopening the app. The bounded disk window prioritizes the current
  track, those three upcoming tracks, and the previous track; interrupted-
  session leftovers expire after 30 minutes.
- On Android, Quick picks that omit catalog duration adopt ExoPlayer's detected
  duration after loading, keeping the timeline and seeking available.
- Desktop also prepares up to three upcoming remote tracks as complete local
  files. Its 12-hour LRU cache keeps at most 24 files, 256 MiB total, and
  128 MiB per track; changing queues or stopping playback releases protection
  without discarding reusable audio. Minimizing or locking the PC keeps the
  player running, while closing the application exits playback.
- The active track is highlighted with a segmented 13-bar equalizer.
- Theme-aware dynamic background derived from the track artwork.
- Animated progress waves use the current artwork's color, with a smooth color
  transition and an accent-color fallback when artwork is unavailable.
- Volume is available directly in the player controls.
- On Windows, Linux, and macOS, choose BStream's audio output device from the
  player's More menu, with independent player volume and crossfade support.
- A native ten-band equalizer is available on Android, iOS, Windows, Linux, and
  macOS from Settings > Playback and the player's More menu. Presets and custom
  curves apply live to both playback decks, with headroom compensation and
  bypass when disabled or flat. Android and iOS use BStream's own PCM DSP without
  depending on vendor audio effects. See [equalizer architecture and tests](docs/equalizer.md).
- On desktop, Space toggles Play/Pause from the mini or full player unless an
  editable text field such as Search currently has focus.
- Synchronized lyrics from Better Lyrics, LyricsPlus, and LRCLIB, with automatic
  word/syllable highlighting when valid timing is supplied and line-by-line or
  plain-lyrics fallback. Supports automatic scrolling, tap-to-seek, and a manual
  timing offset from `-10` to `+10` seconds in `0.50`-second steps. Timed
  instrumental passages respect sustained words before showing a filling wave.
- Sleep timer with quick durations and a custom duration.
- Native system media integration: Android media notifications, iOS and macOS
  Now Playing, Windows SMTC, and Linux MPRIS.
- Source opens use bounded deadlines and generation/epoch isolation. A broken
  decoder or network source cannot hold a newer selection, Stop, or shutdown
  indefinitely, and late events from the retired source are ignored.
- Windows registers a stable application identity so SMTC shows the BStream
  Music name and icon in system media controls.
- Failed-track handling: a track that cannot be downloaded or played does not leave the queue stuck on the previous track.

### Interface

- Responsive mobile and desktop layouts with bounded artwork decoding,
  lazy library lists, 48 dp touch targets, and large-text adaptation.
- System, Light, and Dark themes with eighteen persistent accent palettes.
  Lyrics and the mobile full player use a consistent dark playback surface;
  the desktop full player, browsing, queues, menus, and settings follow the
  selected application theme.
- Navigation remembers only the two most recent views.
- Returning from the player restores the previously opened playlist or section.
- Home displays up to 10 recently played items and 10 playlists. Recent items
  restore their last valid source playlist and fall back safely when that
  playlist no longer exists.
- Without requiring an account, Home learns only from qualified local playback
  events and combines YouTube Music related candidates with BStream's own
  ranking. Personalized shelves include **Because you listened**, **Your
  mixes**, **New for you**, and **Discovery for you**; the previous feed is
  shown instantly while a fresh one is prepared in the background.
- Recommendation learning can be paused or its local history and caches can be
  cleared from Privacy settings without removing downloads, favorites, or
  playlists.
- Subtle gradients, translucent cards, and shared visual controls.
- Spanish, English, Portuguese, French, Korean, Simplified Chinese, and Japanese
  selectable from Settings, including localized release highlights.
- An Application information section in Settings opens an organized About the
  app detail with the current version, optional Ko-fi development support, and
  the official GitHub repository; BStream Music remains free.
- Windows window minimum size of `960 × 600`; the player progressively adapts artwork, text, spacing, and controls to the available height.
- Icons generated from one source asset for Android, iOS, Windows, macOS, and
  Flutter resources.

## TikTok LIVE on Android, iOS, Windows, Linux, and macOS

Every supported BStream platform connects to TikTok LIVE through a client
implemented directly in Dart and turns chat commands into a temporary music
queue. The integration does not launch an external bridge.

Available features:

- Connect using `@username` or `https://www.tiktok.com/@username/live`.
- Detect the user who requested each track.
- Identify followers, subscribers, and moderators from each chat message.
- Configure every command independently for **Everyone**, **Followers**,
  **Subscribers**, and **Moderators**.
- LIVE queue states for searching, downloading, ready, and failed requests.
- A bounded 50-request queue that rejects additional commands explicitly
  instead of allowing an unbounded search/download backlog.
- Up to three requests are resolved concurrently, while completed tracks are
  committed to playback in the same order in which their commands arrived.
- A 30-second search deadline lets later requests continue past a stalled
  lookup; an active library download is allowed to finish normally.
- Command-first chat filtering and early WebSocket acknowledgements avoid
  building full viewer profiles for ordinary comments in busy rooms.
- Reuse tracks that already exist in the library.
- Dynamic synchronization: new requests are added without replacing the current playback.
- Automatically skip requests that fail during download.
- On Windows, expose the current LIVE song and the next four requests as a
  transparent browser overlay at
  `http://overlay.bstreammusic.test/overlay`. Playback, queue, artwork,
  progress, accent, and language changes are pushed immediately over the
  integrated `ws://overlay.bstreammusic.test/ws` connection.

Recognized commands:

```text
!play song name
!skip
!next
!revoke
!stop
revoke!
```

`!play` searches for the first result, prepares it, and adds it to the queue.
`!skip`/`!next` advance playback. `!revoke`/`revoke!` remove the last request
from the LIVE queue, while `!stop` pauses the current LIVE song.

The local LIVE overlay is available only in the Windows build. Connect to LIVE
and enable **Local LIVE overlay** immediately below the connection control.
On first use, Windows asks for administrator confirmation once so BStream can
add its marked `hosts` entry:

```text
127.0.0.1 overlay.bstreammusic.test
```

Afterward, activating the overlay does not need elevation. The name uses the
reserved `.test` namespace, contains neither `localhost` nor a raw IP, and has
no explicit port, while Windows still resolves it directly to this PC. BStream
listens exclusively on `127.0.0.1`; it does not publish the server to the LAN
or Internet. No HTTPS
certificate is created or installed for the overlay.

BStream reports the overlay as active only after the hostname resolves safely
and a direct request to its local `/health` endpoint succeeds. These checks use
bounded retries, never use an HTTP proxy, and release port `80` completely if
startup cannot be verified.

Windows compatibility and environmental limits for this local overlay are
documented in [Windows LIVE overlay compatibility](docs/windows_live_overlay_compatibility.md).
In short, Windows 11 x64 is supported, Windows 10 22H2 x64 is retained as
legacy compatibility, and Windows 11 ARM64 is experimental through x64
emulation; this is not a guarantee for every Windows device or policy.

In TikTok LIVE Studio, add a web/browser source with these settings:

- URL: `http://overlay.bstreammusic.test/overlay`
- Canvas: `1280 × 760`
- Background: transparent; no chroma-key filter is necessary

On desktop, open **Settings → Appearance → Live widget** to preview and select
**Classic** or **Wave**. Classic keeps the compact queue cards. Wave displays
larger artwork, a blurred metadata panel, an animated wave between the playback
times, and a full-width progress bar. Both styles use the app accent and keep
the scene background transparent. The choice is saved and updates an active
Windows browser source immediately; no reconnect is required. The wave pauses
with playback, when the browser source is hidden, and for reduced motion.

Keep BStream running while the source is in use. The page contains its own
HTML, CSS, and JavaScript and receives queue updates from BStream over WS; it
does not contact an external overlay service. Port `80` must be free because an
HTTP URL without an explicit port necessarily uses it; BStream reports an error
instead of stopping or reconfiguring another application that already owns the
port. If Windows access is declined, the rest of BStream remains unaffected and
the overlay can be activated again later.

To preview and style the real HTTP/WS overlay without installing or
connecting the app, run `dart run tool/live_overlay_preview.dart`, open the
printed URL, and press `Ctrl+C` when finished. The same one-time Windows
confirmation is required if the local domain has not been configured yet.
For an isolated preview without configuring the domain, add `--loopback`;
`--style=wave` selects the new design. Run
`node tool/live_overlay_browser_smoke.mjs --capture` with Chrome or Edge
installed to check both layouts and save screenshots under `build/`.

On Android, the connection can continue while the app is normally in the
background as long as its Flutter process remains alive. Force-stopping the app
or Android reclaiming that process also ends the LIVE connection; it is not an
independent background service.

This integration uses an unofficial, reverse-engineered protocol. If TikTok
changes it, the Dart client may need to be updated. BStream Music is not
affiliated with or endorsed by TikTok or ByteDance. BStream can keep its local
processing responsive, but it can only act on chat messages that TikTok
actually delivers to the WebSocket client.

## Platforms and engines

| Platform | Player | Downloads | Notes |
| --- | --- | --- | --- |
| Android | `just_audio` + `audio_service` | Dart InnerTube | `minSdk 24`; optional headless WebView for EJS and Web BotGuard PO tokens; TikTok LIVE; open local audio from Android; release APKs support `armeabi-v7a`, `arm64-v8a`, and `x86_64` |
| iOS | `just_audio` + `audio_service` | Dart InnerTube | iOS 13 or newer; embedded account login and optional headless WebView challenges; background audio and Now Playing; TikTok LIVE; native access to locally available, non-DRM songs in the Media Library; CI publishes an unsigned IPA for use with a compatible external signing tool |
| Windows | `media_kit` | Dart InnerTube | Optional headless WebView for EJS and Web BotGuard PO tokens; SMTC controls, TikTok LIVE, queue side panel, and the integrated loopback-only HTTP/WS LIVE overlay |
| Linux | `media_kit` | Dart InnerTube | Three tokenless/JS-less InnerTube identities (`visionOS`, `androidSdkless`, `visionOS01`); MPRIS controls; TikTok LIVE; Ubuntu 22.04-based x64 installers; requires GTK 3, libmpv, SQLite, and libsecret |
| macOS | `media_kit` | Dart InnerTube | Optional headless WebView for EJS and Web BotGuard PO tokens; Now Playing controls, TikTok LIVE, separate PKG installers for Apple Silicon and Intel; minimum window `960 × 600` |

YouTube playback and downloads prefer the best available native M4A/AAC stream,
otherwise the best original compatible audio stream. When the current network
profile requests High, the optional resolver verifies a matching recording
and the available higher-quality rendition. Playback starts
YouTube immediately and looks for the improvement in the background; downloads
select the verified rendition before transferring the file and fall back to
YouTube if the optional CDN fails. Search results and all library metadata keep
their YouTube Music identity. Renditions and partial downloads from different
providers have separate cache/file identities. Desktop uses its single saved
quality without querying the connection type. On mobile, unknown connectivity
uses Standard and Ethernet uses the Wi-Fi profile. Connection checks are shared
and event-driven, without internet polling.

Audio add-ons use the [BitChord HTTP contract](https://bitchord.kushagrasingh.in/docs)
with HTTPS manifest, search, and stream endpoints. BStream checks the FLAC
header and duration before accepting stereo 16-bit or 24-bit FLAC from
44.1 to 192 kHz. The
upgrade accepts a runtime difference of up to three seconds during recording
matching and decoded playback. HTTP add-ons with missing catalog durations
can supply a measurable FLAC stream. BStream also accepts the
`/stream?id=…` route used by older bridges.
The manifest can restrict the source to streaming. BStream imports all four
modules in the [WioLand catalog](https://github.com/Wiojelt/WioLand/tree/main/bitchord)
using native adapters for its published source descriptors: Wiochord Lossless
(a group of the enabled members), Dial Monochrome, PencariMusic and Internet
Archive. Re-add the catalog URL to import newly supported modules without
overwriting existing source preferences. The group compares verified FLAC
renditions, skips disabled members, and never downloads the remote JavaScript
modules. Internet Archive selects matching unrestricted audio files from item
metadata rather than assuming that the first file contains the requested song.
Monochrome can also use its direct audio API or a
[compatible HTTP bridge](https://github.com/acedreamer/bitchord-monochrome-addon#-api-specification).
[Mornye bundles](https://mornye.com/docs) use a separate JavaScript runtime
and require an HTTP bridge to be used as BStream sources.

The JioSaavn adapter uses bounded public API requests and URL decoding in Dart,
requires the catalog's actual 320 kbps flag and a small playable-CDN range probe,
and uses the reference client's catalog compatibility headers only on JioSaavn
API requests. These headers are not forwarded to audio CDNs, YouTube or player
requests. Technical labels reuse the local MP4/AAC header parser to obtain the
selected stream's declared bitrate, sample rate and channels. The optional
header lookup reuses the verification prefix, skips audio payloads and has
bounded bytes, requests and elapsed time; unavailable details remain unknown
without preventing a verified source upgrade. Catalog availability depends on the track
and region; an unavailable recording remains on YouTube. Its source-upgrade
behavior was researched against [BitChord](https://github.com/kushagrasinghx/BitChord)
and implemented independently for BStream's existing playback infrastructure.

BStream preserves the original audio samples and does not extract, remux, or
transcode them. Compatible downloaded files receive
embedded title, artist and album before entering the library, reusing the
resolved catalog data. Container detection uses the file contents, with these
tagging capabilities:

| Audio container | Embedded artwork | Tag format |
| --- | --- | --- |
| M4A / audio-only MP4 (AAC or ALAC) | Yes | iTunes `ilst` |
| MP3 | Yes | ID3v2.3 / ID3v2.4 |
| FLAC | Yes | Vorbis comments and PICTURE |
| Ogg Opus / Ogg Vorbis | Yes | Comments and METADATA_BLOCK_PICTURE |
| WAV (RIFF PCM/float) | Yes | ID3 chunk |
| APE (Monkey's Audio) | Yes | APEv2 |
| Audio-only WebM / Matroska (Opus/Vorbis) | External cached image | Text Tags |

Embedded covers reuse the saved JPEG/PNG thumbnail. WebM's supported subset
does not include cover attachments, so its image remains in the existing cache;
tagging never changes the container or renames the file. Tagging runs outside
the UI thread, copies media in bounded blocks and validates a temporary file
before replacing the original. The format writers share atomic publication and
copying, while FLAC and Ogg share comment/picture handling. Existing unrelated
tags are preserved; repeating the same update skips rewriting the audio. Unsafe,
malformed or unsupported layouts retain the original download, including
encrypted streams, multiplexed/chained Ogg, RF64 and unsupported legacy ID3 flags.
Library metadata remains in SQLite and artwork is also kept as a separate
thumbnail for fast browsing. The downloaded-songs menu can update existing
owned downloads from their saved metadata without downloading them again;
files currently open in the player are skipped.

Playback of the app-owned library uses its SQLite-backed track records and
shared in-memory state for titles, artists, albums and cached artwork. Embedded
tags are kept for portability; the player does not reread them to rebuild that
information when a song starts. The Local tab has a separate device catalog:
desktop scans read text tags in a background isolate, while Android and iOS
reuse their native media indexes. Filtering, revisiting the tab and playback
reuse each catalog's session snapshot; refreshing updates the device catalog.
Mobile device artwork is requested separately on demand rather than extracted
for every song during a library scan. Desktop text scans skip embedded images.

BStream does not invoke or bundle standalone `ffmpeg` or `ffprobe`
executables. Desktop playback still relies on the codec libraries included by
`media_kit`/libmpv; those libraries decode M4A, Opus, and other formats during
playback, but they are not a transcoding or download post-processing step.

Lyrics are requested from the selected Better Lyrics, LyricsPlus, and
[LRCLIB](https://lrclib.net) providers when the lyrics view is opened. BStream
sends the current title, artist, duration, and album when available, identifies
itself with the required client header, and keeps bounded 15-minute in-memory
caches of at most 24 songs per provider to avoid duplicate requests. Word timing
from TTML, LyricsPlus words/syllables, and Enhanced LRC is retained in that cache.
Lyrics are not embedded in downloaded audio files, and this cache disappears
when the app process closes.

## Architecture

The interface is isolated from SQLite, the media engines, and provider
protocol details. Communication flows through entities, use cases,
repositories, providers, and interchangeable services. The remote catalog,
playback, and download stack is implemented directly in Dart without a
vendored extractor library or companion resolver runtime.

```text
lib/
  core/
    constants/
    errors/
    platform/
    utils/
  features/music/
    domain/
      entities/
      repositories/
      usecases/
    data/
      datasources/
      models/
      repositories/
    presentation/
      pages/
      providers/
      widgets/
  platform_channels/
  services/
    downloader/
    youtube_music/
      playback/
    live/
    lyrics/
    media_session/
    player/
    storage/
third_party/
  piratetok_live/
```

The main contracts are `DownloaderService`, `AudioStreamResolver`,
`PlayerService`, `LyricsService`, and `LibraryRepository`. The
InnerTube playback implementation is isolated under
`lib/services/youtube_music/playback/`; downloader and resolver adapters expose
it through the app contracts without leaking protocol types. Android uses
platform channels for unrelated native tasks; YouTube resolution and transfer
remain inside the Dart service layer on every platform.

## Development requirements

- Stable Flutter 3.47.9 or newer, compatible with Dart `^3.12.0`.
- Android Studio and Android SDK for Android development.
- Visual Studio/Build Tools with **Desktop development with C++** for Windows.
- The pinned NuGet CLI on `PATH` for Windows plugin dependencies (the build
  bootstrap below installs it when needed).
- A stable Rust toolchain with the MSVC x64 target for Windows SMTC builds.
- Clang, CMake, Ninja, GTK 3, libmpv, SQLite, and libsecret for Linux.
- A Mac with Xcode and CocoaPods to build and test iOS or macOS. Creating the
  unsigned iOS application and IPA needs no Apple certificate; direct device,
  TestFlight, and App Store installation still require an accepted signature
  and provisioning method.

CI uses Flutter 3.47.9 for every target. Each build packages the matching
Flutter engine with the application. Android keeps Flutter's automatic
renderer selection; Liquid Glass rendering paths depend on the platform and
available shader support.

Check the environment with:

```powershell
flutter doctor -v
flutter pub get
```

## Run the project

```powershell
flutter run -d windows
flutter run -d android
flutter run -d <ios-device-id>
flutter run -d linux
flutter run -d macos
```

List available devices with:

```powershell
flutter devices
```

## Windows build dependencies

The Windows WebView login needs the NuGet CLI at build time. The project now
bootstraps the pinned, checksum-verified CLI automatically during CMake
configuration, so the normal command is enough:

```powershell
flutter clean
flutter pub get --enforce-lockfile
flutter build windows --release
```

If an older generated build still reports `NUGET-NOTFOUND`, delete
`build/windows` once and rerun `flutter run -d windows`; CMake will install the
same pinned tool automatically. The bootstrap also works around the hidden
`AppData` path bug in `smtc_windows` 1.1.0, which otherwise appears as a
misleading `Get-Item C:\\Users\\...\\AppData` error.

The script downloads NuGet `6.12.2` from the official distribution endpoint,
verifies its SHA-256, and stores it under the user/runner tool directory. A
WebView2 Runtime is required to run the login screen on the Windows machine;
it is not required merely to compile the application.

Windows Release builds need no YouTube resolver executable. Playback,
downloads, EJS challenge handling, and optional Web PO-token generation are
provided by the Dart application and its headless WebView runtime.

## iOS support

The iOS runner targets iOS 13 or newer. It registers the `bstreammusic` custom
URL scheme, keeps account credentials in the system Keychain, and enables the
audio background mode for lock-screen and Now Playing controls. Remote search,
playback, downloads, embedded YouTube Music account login, TikTok LIVE, backup
export, and CSV export are adapted to iOS. The system document picker handles
exports outside BStream's sandbox.

The ten-band equalizer uses an in-place native PCM tap and shares presets and
settings with the other players. Optional silence skipping uses conservative
native analysis, bounded to 12 seconds ahead, followed by exact source-clock
seeks. It does not send PCM to Dart or change the user's volume. Protected,
live/HLS, and unreadable sources report unavailable processing and retain
ordinary playback. See [iOS audio processing](docs/ios_audio_processing.md) for
the buffering, caching, compatibility limits, and Apple-host test commands.

The Now Playing home-screen widget is available on iOS 14 or newer (small and
medium sizes). Its artwork and metadata are copied into the shared App Group
`group.com.bstream.bstreamMusic`; the widget never starts an audio engine or
downloads music. Its controls open BStream to execute playback actions. For
device signing, register that App Group for **both** the Runner and
`com.bstream.bstreamMusic.NowPlayingWidget` extension and sign both targets
with profiles that include the entitlement. An external signing tool that
strips the group entitlement or does not sign the extension cannot provide a
working widget. The Android home-screen widget uses the active media session
for its transport controls.

With the user's Media Library permission, the Local view reads songs through
`MPMediaLibrary`. Only media that is downloaded to the device, exposes a
playable asset URL, and is not DRM-protected is listed. Cloud-only Apple Music
items remain unavailable until iOS downloads them locally. BStream's downloaded
tracks remain in its own library as on the other platforms.

The app cannot claim public `youtube.com` links as Universal Links because
those domains do not publish an association for BStream; app-owned
`bstreammusic://` links remain supported.

The repository's CI compiles both an unsigned simulator application and an
unsigned Release application for physical devices. It packages the latter as
`BStream-Music-<version>-iOS-unsigned.ipa` and uploads it to the corresponding
GitHub Actions run; it does not sign the package or publish it to a store.

The unsigned IPA can be used as input for an external signing or sideloading
tool such as GBox. It is not directly installable in its unsigned state: the
chosen tool must sign or re-sign it using credentials and provisioning that the
target device accepts. GBox and similar services are independent of BStream,
and their availability and compatibility are not guaranteed by this project.

Media Library behavior must be tested on a physical device because it is not
available in the simulator. Xcode device deployment, TestFlight, and App Store
distribution require the corresponding Apple signing and provisioning setup.

## macOS permissions

The application is distributed outside the Mac App Store. App Sandbox is
disabled so BStream can access the selected download folder and make network
connections. Hardened Runtime remains enabled for Developer ID signing and
notarization. Release bundles contain no external YouTube resolver or
JavaScript runtime. TikTok LIVE uses the same in-process Dart transport on
macOS as on Android, Windows, and Linux.

The native macOS window uses the same `960 × 600` minimum as Windows.

## Linux runtime dependencies

Linux bundles contain no external YouTube resolver or JavaScript runtime. The
target system must provide GTK 3, libmpv, SQLite, and libsecret runtime
libraries for the application, secure storage, and its `media_kit` player. The
DEB and RPM declare these dependencies so the package manager installs them.

## TikTok LIVE client

TikTok LIVE networking, reconnection, Protobuf decoding, command parsing, and
WebSocket keepalive handling run inside the Dart application. Builds do not
bundle or start a companion runtime for this integration.

The transport uses an audited in-tree fork of the 0BSD-licensed
`piratetok_live` 0.1.5 project. See
[Third-party notices](THIRD_PARTY_NOTICES.md) for attribution.

## Android

YouTube stream resolution and downloads stay in the Dart service layer:

```text
lib/services/youtube_music/playback/
lib/services/downloader/innertube_audio_resolver.dart
lib/services/downloader/innertube_download_service.dart
lib/services/downloader/http_audio_transfer.dart
assets/youtube/po_token.html
```

The playback service routes requests through a maintained InnerTube client
ladder, bootstraps matching page/client context, validates stream ranges, and
falls back between client profiles when a request is rejected. Pinned EJS
modules solve player challenges through the headless WebView runtime, while
Web BotGuard PO tokens are generated only for profiles that require them and
never substitute an unbound fallback token. Downloads reuse the same resolved
streams and a resumable `dart:io` transfer. Android carries no external
resolver executable or embedded resolver runtime.

The remaining app-specific native Android integration is limited to platform
features that Flutter cannot provide directly:

```text
android/app/src/main/kotlin/com/bstream/bstream_music/MainActivity.kt
android/app/src/main/kotlin/com/bstream/bstream_music/ExternalAudioIntentHandler.kt
android/app/src/main/kotlin/com/bstream/bstream_music/LauncherActivity.kt
```

Those classes handle audio-service activity integration, file export, supported
links, screen flags, notification and media permissions, local/external audio
intents, artwork loading, and launcher transitions. There is no native
YouTube-resolver MethodChannel.

Release builds support the 32-bit `armeabi-v7a` (ARMv7), 64-bit `arm64-v8a`
(ARMv8), and emulator/device `x86_64` ABIs. All require Android 7.0 or newer
through the shared `minSdk 24` baseline.

### Release signing

Copy `android/key.properties.example` to `android/key.properties` and configure a key outside the repository:

```properties
storeFile=../release/bstream-upload-keystore.jks
storePassword=...
keyAlias=bstream
keyPassword=...
```

These environment variables are also supported:

```powershell
$env:BSTREAM_ANDROID_STORE_FILE="D:\keys\bstream-upload-keystore.jks"
$env:BSTREAM_ANDROID_STORE_PASSWORD="..."
$env:BSTREAM_ANDROID_KEY_ALIAS="bstream"
$env:BSTREAM_ANDROID_KEY_PASSWORD="..."
```

`android/key.properties`, `*.jks`, and `*.keystore` are excluded from Git.

GitHub Actions uses the same signing key through encrypted repository secrets:

```text
BSTREAM_ANDROID_KEYSTORE_BASE64
BSTREAM_ANDROID_STORE_PASSWORD
BSTREAM_ANDROID_KEY_ALIAS
BSTREAM_ANDROID_KEY_PASSWORD
```

The workflow verifies the signature and architectures of each APK before uploading it.

## Database, favorites, and backups

- Android, iOS, and macOS use `sqflite`; Windows and Linux use
  `sqflite_common_ffi`.
- Incremental migrations preserve existing libraries.
- Favorites are implemented as a reserved local playlist (`bstream:favorites`),
  so no separate table is required. After account consent, it is bound to
  YouTube Music's special **Liked Music** collection (LM/VLLM): likes and
  unlikes use the same conservative playlist sync engine, without importing a
  duplicate playlist. “Episodes for later” is ignored during account bootstrap.
- ZIP backups contain the database, `audio/`, `thumbnails/`, and a manifest.
  Downloaded tracks are grouped into playlist folders; unassigned tracks get
  a Downloaded songs folder when playlists are present. Each audio file is
  included once, with portable M3U8 lists referencing shared songs from their
  first playlist. Without playlists, audio stays in one folder. Restoring keeps
  every playlist membership and its order, and older backups remain supported.
  See [ZIP backup format](docs/backup_format.md).
- The Storage page separates local ZIP backup transfer from portable CSV
  transfer. BStream CSV preserves playlist membership and order; importing can
  resolve up to three missing tracks concurrently, and BStream Music,
  MetroList, Harmony/RiMusic, or Soundiiz can be selected as export profiles.
- Restore validates the manifest, archive paths and limits, SQLite integrity,
  schema, and version before touching local data. Database and media changes
  are staged on their destination filesystems and rolled back if activation
  fails.

## Generate icons

The source asset is `assets/icons/source/ico.png`. Regenerate all variants with:

```powershell
.\scripts\generate_app_icons.ps1
```

The script generates Android mipmaps, opaque iOS AppIcon assets, the Windows
`.ico`, the macOS AppIcon, and Flutter resource variants.

## Build

```powershell
flutter build windows --release
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64,android-x64
flutter build linux --release
```

On a Mac:

```bash
flutter build macos --release
flutter build ios --simulator --no-codesign
flutter build ios --release --no-codesign
```

The first iOS command produces a simulator application; the second produces the
unsigned device `Runner.app` that CI places inside the standard IPA `Payload/`
layout. After configuring an Apple development team and App Store provisioning,
a maintainer can instead create a signed archive locally with
`flutter build ipa --release`.

Typical artifacts:

```text
build/windows/x64/runner/Release/bstream_music.exe
build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk
build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
build/app/outputs/flutter-apk/app-x86_64-release.apk
build/linux/x64/release/bundle/bstream_music
build/macos/Build/Products/Release/bstream_music.app
build/ios/iphonesimulator/Runner.app
build/ios/iphoneos/Runner.app
dist/BStream-Music-<version>-iOS-unsigned.ipa
```

## Release packages with GitHub Actions

The `Release installers` workflow generates signed Android APKs and independent
Release installers for Windows, Linux, and both macOS architectures. Its iOS
job analyzes the project, runs the focused platform tests, compiles unsigned
simulator and device applications, packages the device application as an
unsigned IPA, verifies its structure, and uploads it as a GitHub Actions
artifact. The workflow can be run manually from the **Actions** tab and also
runs for pull requests, pushes to `main`, and `v*` tags.

Desktop jobs build and verify installers without downloading or bundling an
external YouTube resolver. The TikTok LIVE client is also part of the Dart
application and needs no additional runtime. Artifacts are retained for 30
days:

```text
BStream-Music-<version>-Android-Universal-ARM.apk
BStream-Music-<version>-Android-armeabi-v7a.apk
BStream-Music-<version>-Android-arm64-v8a.apk
BStream-Music-<version>-Android-x86_64.apk
BStream-Music-<version>-Windows-x64-Setup.exe
BStream-Music-<version>-linux-amd64.deb
BStream-Music-<version>-linux-x86_64.rpm
BStream-Music-<version>-macOS-arm64.pkg
BStream-Music-<version>-macOS-x64.pkg
BStream-Music-<version>-iOS-unsigned.ipa
```

### Which file should I install?

- **Android phones and tablets when unsure:** install `BStream-Music-<version>-Android-Universal-ARM.apk`.
  It supports both 32-bit and 64-bit ARM. Use an architecture-specific APK for a smaller download.
- **64-bit ARM Android devices:** install `BStream-Music-<version>-Android-arm64-v8a.apk`.
- **Older 32-bit ARM Android devices:** install `BStream-Music-<version>-Android-armeabi-v7a.apk`.
- **Android x86_64 devices and emulators:** install `BStream-Music-<version>-Android-x86_64.apk`.
- **iPhone and iPad:** download
  `BStream-Music-<version>-iOS-unsigned.ipa` from the artifacts of a successful
  **Release installers** run in GitHub Actions, then supply it to GBox or
  another compatible signing/sideloading tool. The IPA is deliberately
  unsigned and cannot be installed directly without being signed or re-signed
  by that tool. For Apple's supported development path, run it from Xcode or
  Flutter on a Mac with a development team configured.
- **Windows 64-bit:** open `Setup.exe`. The per-user installer does not require
  administrator access, shows a language selector, creates a Start Menu
  shortcut, and lets you choose whether to create a desktop shortcut. The
  uninstaller entry is displayed as `BStream Music` without the version number.
- **Ubuntu, Debian, Linux Mint, and derivatives:** install the `.deb` with `sudo apt install ./BStream-Music-<version>-linux-amd64.deb`.
- **Fedora, RHEL, and derivatives:** install the `.rpm` with `sudo dnf install ./BStream-Music-<version>-linux-x86_64.rpm`.
- **Mac with Apple Silicon (M1, M2, M3, M4, or later):** open `BStream-Music-<version>-macOS-arm64.pkg`.
- **Mac with an Intel processor:** open `BStream-Music-<version>-macOS-x64.pkg`.

An `.app` is the complete application and should be opened as one unit, not by entering its `Contents`, `Frameworks`, or `Resources` folders. The `.pkg` installer places `BStream Music.app` in `/Applications` automatically.

The automated installers are not signed with commercial certificates yet. Windows may show a SmartScreen warning and macOS may show a Gatekeeper warning. Public distribution without those warnings requires a Windows code-signing certificate and Apple Developer ID certificates with notarization.

The version is defined in `pubspec.yaml`, while the text shown inside the application is defined in `lib/core/constants/app_constants.dart`.

## Quality

```powershell
dart format .
flutter analyze
flutter test
```

The current test suite covers models, use cases, services, the sleep timer,
TikTok permissions, navigation, favorites, queue behavior and reordering,
external Android audio, iOS platform/login/local-media/export routing, themes,
artwork handling, backup validation, mobile adaptation, and the Windows player
at minimum size.

The release workflow runs formatting, static analysis, and the complete test
suite before any installer job. Pull-request runs are cancelled when a newer
commit supersedes them.

## Files not published

The repository deliberately excludes:

- Builds, APKs, IPAs, EXEs, and distribution packages.
- Local developer tool caches and their auxiliary directories.
- Signing keys, passwords, and local Android configuration files.
- Databases, downloaded music, thumbnails, and user backups.
