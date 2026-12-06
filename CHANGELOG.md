# Changelog

## Unreleased

### Added

- Added support for external audio source add-ons.
- Audio Sources in Integrations, with mandatory YouTube Music and optional
  JioSaavn enabled by default. Data saving offers separate streaming and download
  quality choices, with Wi-Fi and cellular streaming profiles on mobile.
- Background same-recording JioSaavn quality upgrades that reuse the existing
  standby playback deck, retain queue/position/catalog metadata and fall back
  to YouTube when no verified higher-quality recording is available.
- Actual Low/Standard/High audio quality and current-track upgrade status in a
  headphones capsule beside the playback times in all player styles, localized
  in all seven languages.
- Read JioSaavn's actual codec, declared bitrate, sample rate and channels with
  the shared local MP4/AAC parser and a bounded, cached header lookup.
- Embed title, artist, album and cached artwork in compatible M4A/audio MP4
  (AAC/ALAC), MP3, FLAC, Ogg Opus/Vorbis, WAV and APE files, plus text tags in
  audio-only WebM/Matroska Opus/Vorbis downloads. WebM artwork remains cached
  separately, preserving its container and filename.
- Detect metadata containers from file contents and share format-specific
  comment/picture handling, bounded copying and validated atomic publication,
  without transcoding the audio. Metadata is written in a bounded background
  task before library publication, with atomic replacement and the original
  file retained when tagging fails or a container layout is unsupported.
- Update existing downloaded files from their saved library metadata through
  the downloaded-songs menu, without new network requests.

## 1.3.1+141 — 2026-12-05

### Fixed

- Restore native adaptive UI frame scheduling, without the 90 FPS ceiling
  or Android refresh-rate vote that reduced fluidity on 120 Hz displays.
  Keep the existing decorative animation limits, automatic graphics-backend
  selection, and custom release engine unchanged.
- Use Android versionCode 4141 for in-place updates.

## 1.3.1+140 — 2026-12-05

### Improved

- Keep the UI frame rate adaptive with a ceiling of 90 FPS, preserving
  existing lower animation limits and the custom Flutter engine's default
  compatible graphics-backend selection.
- Open the installed audio-source editor from its card, keeping activation
  on the separate switch and making edit/removal accessible.
- Resolve independently verified FLAC downloads without a redundant
  YouTube media lookup; overlap up to two independent native source lookups
  for automatic streaming comparisons and avoid redundant standby seeks.
- Batch large playlist queue publications and cancellations, cache shared
  artwork, and narrow duplicate lookups in SQLite to reduce work during
  bulk downloads while keeping ordinary playlist transfers serial.
- Add local Android integration benchmarks for large queues and WioLand
  latency. Use Android versionCode 4140 for in-place updates.

## 1.3.1+139 — 2026-12-05

### Added

- Native WioLand catalog support for Wiochord Lossless, Dial Monochrome,
  PencariMusic and Internet Archive. The aggregate compares enabled members
  without duplicate requests, and individual providers remain selectable for
  streaming and downloads.
- Resolve Internet Archive recordings from matching public file metadata,
  not the first file in an item. Verify true FLAC precision and duration on
  all providers, with bounded lookup deadlines and safe failover.
- Preserve existing preferences and disabled sources when reimporting a
  catalog, including Monochrome endpoints previously saved with a slash.
- Use Android versionCode 4139 for in-place updates.

## 1.3.1+138 — 2026-12-04

### Improved

- Download external FLAC entities with a continuous HTTP transfer rather than
  mandatory 4 MiB requests; retain validated range resumption, duration and
  precision checks, retry budgets, and atomic file publication.
- Batch disk writes and limit intermediate download progress events to eight
  per second, while reporting first bytes, retries and completion promptly.
- Reuse recent verified FLAC sources across streaming and downloads, prefer
  regular prefix probes for Monochrome-compatible extensions and shorten the
  fallback window for other stalled range probes.
- Reduce ordinary Android playback/rebuffer startup targets to two/three
  seconds, keeping the existing five-second lookahead for skip-silence.
- Use Android versionCode 4138 for in-place updates.

## 1.3.1+137 — 2026-12-04

### Fixed

- Recognize explicitly empty YouTube Music Liked Music responses without
  generating likes, unlikes or ordinary playlist edits; keep unknown responses
  non-destructive and expose safe schema diagnostics.
- Give ordinary public playlists an independent 5,000-row safety bound and
  follow scoped continuations instead of stopping after the first 100 songs.
  Incomplete reads remain visibly incomplete and cannot be bulk-imported as a
  complete collection.
- Use Android versionCode 4137 for in-place updates.

## 1.3.1+136 — 2026-12-04

### Fixed

- Recognize the authenticated YouTube Music library's new-playlist control
  instead of treating it as an incomplete playlist record, allowing initial
  bidirectional playlist synchronization to proceed safely.
- Keep the latest sync status visible in the account dialog, report verified
  uploads and imports, and distinguish deferred/incomplete sync from a lack
  of conflicts.
- Use Android versionCode 4136 for in-place updates.

## 1.3.1+135 — 2026-12-04

### Changed

- Match the playback quality label to the song title color in all player
  styles, and gently pulse the label while audio quality is being upgraded.
- Support verified 16-bit and 24-bit FLAC from audio add-ons, preferring the
  highest available recording quality.
- Improve recovery of external audio streams and downloads on slow or
  intermittent connections, including safe retries, continuation of partial
  downloads and playback from the last position.
- Use Android versionCode 4135 for in-place updates.

## 1.3.1+134 — 2026-12-04

### Added

- Store annual listening history, including qualified plays, listening time,
  manual skips, track and artist metadata, album, source and release year when
  available, with no statistics screen and no retention cap on the annual
  history.

### Changed

- Raise the animated lyrics gradient to 30 FPS.
- Use Android versionCode 4134 for in-place updates.

## 1.3.1+133 ? 2026-12-04

### Changed

- Android Release builds use the pinned Flutter 3.47.9-custom.1 engine for
  ARMv7, ARM64 and x86_64, preferring Impeller OpenGL ES with engine fallback.
- Preserve Android signing identity and use versionCode 4133 for in-place updates.

## 1.3.1+132 — 2026-11-12

### Added

- A 5-band equalizer is now available.
- Support for higher quality audio whenever available.
- Added the new Spotify Style player.
- Added filtering options in the Local music tab.
- Added support for word-synchronized lyrics when word timing is available,
  with line-by-line synchronization retained as the fallback.
- Custom artwork for saved playlists, including Favorites. Tapping the cover
  offers Random or Custom, with gallery selection and the shared square crop
  editor. Saved covers are reused by library rows, playlist headers, backgrounds
  and playlist pickers, and remain available after media moves or ZIP restores.

### Changed

- Improved and optimized the layouts of the player styles.
- Improved the design of the Settings tab.
- Playback waves now share the artwork color extraction and cache used by
  playback menus, retaining the app accent when artwork is unavailable.
- Updated the minimum Flutter version and CI builds to stable 3.47.9.
- Retained Liquid Glass filters and painted optics during navigation, with
  full droplet growth and refraction reserved for dragging.
- Shortened navigation droplet travel to 220 ms and retained its optical
  subtree while moving between tabs.
- Hidden the bottom menu and mini player while the software keyboard is
  visible, retaining their state without painting or running animations.
- Changed keyboard chrome transitions to a subtle 2% zoom and fade: 100 ms
  to reappear and 80 ms to hide, starting immediately when visibility changes.
- Resumed visible glass effects 50 ms after the last keyboard inset change.

### Fixed

- Prevented interrupted remote loads from restarting the newly selected song
  after rapid skips.
- Removed lower-edge seams from expanded animated artwork and Spotify Canvas
  without adding video decoders or blur passes.
- Preserved full-player artwork through its exit transition.

## 1.2.9+129 — 2026-10-12

### Added

- Added desktop LIVE widget style selection with Classic and Wave previews.
- Added a home-screen player widget.
- Added custom app backgrounds using images selected from the gallery.
- Added app-wide font customization.
- Added multi-selection in albums, mixes, and search results, with actions to
  add the selected songs to a playlist or download them.
- Added Portuguese, French, Korean, Chinese, and Japanese language support.

### Changed

- Optimized animated artwork performance.
- Improved interface performance and smoothness.
- Album, mix, and artist backgrounds now inherit a subtle gradient from their
  cover artwork.

## 1.2.8+128 — 2026-09-17

### Added

- Added the Classic Vinyl full-player style with a rotating record, animated
  tonearm, responsive control spacing, and portrait/landscape adaptation.
- Added conservative Android silence skipping for streamed and downloaded
  tracks. RMS hysteresis, musical-peak protection, preserved margins, and
  separate edge/internal thresholds avoid cutting quiet passages, reverb, and
  intentional short pauses while remaining compatible with crossfade.
- Added mobile mini-player navigation gestures: swipe left for Next and right
  for Previous. The content follows the finger with bounded resistance, short
  drags settle without navigating, and screen readers expose equivalent
  actions.
- Added a timed wave indicator for instrumental gaps in synchronized lyrics.
  It fills until the next lyric and stops ticking while paused or when reduced
  motion is enabled.

### Changed

- Completed responsive horizontal layouts for the full-player styles, with a
  large artwork area on the left and metadata, timeline, and controls using the
  available space on the right across compact and large phones.
- The full player and Lyrics now keep the same dark playback presentation when
  the application theme is Light. Browsing, queues, popup menus, and settings
  continue to follow the selected application theme.
- Retuned lyric line changes and automatic recentering for quicker but smoother
  movement without opacity, scale, or scroll snaps during short lines and
  seeks.
- Refined Expanded artwork to preserve more of the lower cover before it blends
  into the background, and made animated-cover motion slightly more visible
  without changing the particle treatment.
- Reduced unnecessary rebuilds, filtered layers, and competing animation work
  across playback, lyrics, navigation, library cards, marquees, equalizers,
  progress bars, and wave controls for steadier frame delivery.
- Hardened TikTok LIVE connection bootstrap with alternate page discovery,
  coherent signing fallbacks, retry classification, bounded backoff, and stale
  attempt isolation so active rooms reconnect more reliably.

### Fixed

- Kept Android playback position synchronized after silence is shortened,
  including after backward seeks and for both streamed and downloaded tracks.

## 1.2.7+127 — 2026-09-08

### Added

- Added a responsive Search discovery grid with localized YouTube Music moods
  and genres. It keeps an offline-safe curated catalog and falls back to the
  regular music search when a remote category layout is unavailable.
- Added the Expanded artwork style, which extends and blurs the cover
  continuously in both full-player layouts.
- Expanded TikTok LIVE command permissions with audience filters for Everyone,
  Followers, Moderators, and Subscribers.
- Added Local LIVE overlay on Windows: a transparent, loopback-only web overlay
  at a TikTok LIVE Studio-compatible local domain. It shows the current song,
  playback progress, artwork, and up to four upcoming LIVE requests.

### Changed

- Improved animated artwork with smaller and more varied particles, mixed
  focus, smoother trajectories, and more natural wind-like movement.
- Refined the Local LIVE overlay with compact cards, elapsed and duration
  counters, artwork-aware accent colors, an inline BStream logo beside the
  current song title, and keyed queue transitions without flicker when requests
  are added, removed, or updated.
- Hardened Local LIVE overlay startup on Windows with strict loopback DNS and
  HTTP health verification, bounded retries, complete socket cleanup, and
  distinct diagnostics for occupied or reserved ports, cancelled elevation,
  unavailable PowerShell, and managed-device policy blocks.

### Fixed

- Fixed delayed song and video artwork loading in search, playback, and
  downloaded/offline tracks by preserving and resolving the correct cached
  artwork source.

## 1.2.6+126 — 2026-09-02

### Changed

- Added the native iOS 13+ runner and completed the mobile platform routing for
  playback, background audio/Now Playing, secure embedded account login,
  headless WebView challenges, downloads, TikTok LIVE, deep links, local
  Media Library songs and artwork, and document-picker backup/CSV export. iOS
  now rebuilds sandbox-relative media paths after container changes, uses the
  bounded mobile stream cache, and is validated in CI with focused tests plus
  unsigned simulator and Release device builds. CI packages the device build
  as `BStream-Music-<version>-iOS-unsigned.ipa` for use as input to external
  signing or sideloading tools; the artifact is not directly installable until
  such a tool signs or re-signs it. Existing Android, Windows, Linux, and macOS
  platform paths remain unchanged.
- Added an optional cross-platform Liquid Glass appearance for application
  surfaces and the mini player, including neutral transparency, continuous
  superellipse clipping, uniformly backdrop-adaptive edge refraction, and
  hover-only droplets implemented entirely in Flutter. Song and Settings
  cards retain their regular Material treatment, and tab headers remain
  edge-to-edge instead of becoming rounded glass cards. Light mode now adds a
  milky-white veil and an exterior-only shadow so controls remain legible
  without giving translucent light surfaces a gray cast. Its navigation icons
  and mini-player metadata use pure black for reliable contrast. Dark glass
  now uses a lighter neutral wash and hover droplet so more backdrop chroma
  remains visible without changing its adaptive rim. Edge-to-edge tab headers
  now use one flat glass wash without the capsule shadow, Fresnel rim, or
  duplicate Material overlays that previously appeared as stacked rectangles.
  Accent and Transparent optics remain unchanged.
- In Accent and Transparent modes, bottom navigation now hides smoothly during
  downward browsing and returns on upward scrolling while the mini player
  occupies the released space. Liquid Glass instead compacts into an animated
  Home, mini-player, and detached Search row; Home or upward scrolling expands
  the full Home, Local, Library, and Settings menu again. The compact mini
  player now keeps its full translated hit-test area, so taps always open the
  player instead of reaching the browsing content underneath.
- The compact Liquid Glass Home control is now icon-only, matching the detached
  Search control while retaining its full accessible label and tap target.
- Appearance settings now offer BStream Music and Apple Music Style full-player
  layouts. The Apple layout uses the artwork-blurred background, compact square
  cover, inline favorite/menu actions, remaining-time seek bar, Apple-like
  transport and volume rows, and the supported Lyrics, shuffle, repeat, and
  queue actions. Its cover flexes so standard phones from 320x568 upward and
  mobile landscape keep the complete player in one non-scrolling viewport;
  only extreme reduced-height or 300-percent accessibility layouts retain a
  scroll fallback. The Apple layout uses uniform 7 px progress and volume
  tracks without circular indicators, while BStream Music retains its animated
  wave seek bar and compact volume thumb. Metadata actions align with the
  artist row, transport controls use the reference proportions, and time
  labels follow the track insets. Share now lives inside the overflow menu in
  both layouts, while BStream Music also retains its direct shortcut beside
  Favorites. The Apple trigger keeps a 48 px touch target without applying that
  constraint to the popup route. Mobile Apple spacing now places the cover
  closer to the grabber and grows it responsively while preserving safe-area
  clearance, the non-scrolling short-phone layout, and landscape adaptation.
- Added an Animated artwork option under Appearance > Player, enabled by
  default for both new and existing installations. The large player cover uses
  independent closed loops for a 28-second zoom, 31-second 7 x 4 px pan, and
  35-second 3D drift capped at +/-0.3 degrees X, +/-0.4 degrees Y, and +/-0.12
  degrees Z with 0.00085 perspective. A viewport-aware crop guard prevents
  moving edges from becoming visible. Pausing playback freezes all motion at
  its current phase and resuming continues without a jump. It remains static
  for reduced motion, hidden player tabs, app backgrounding, missing artwork,
  or when the preference is disabled.
- Mobile Lyrics now morphs smoothly between its portrait header and landscape
  playback companion after the first stable rotation frame, while preserving
  the same lyrics scroll state. Its companion uses the same uniform linear
  Apple seek track without a thumb in every player style. Reduced-motion mode
  switches immediately, and the active Android lyric now keeps a clean white
  foreground with a mobile-compensated layered outer glow that remains as visible as desktop,
  without the former foreground shader or an additional render layer.
- Renamed the visible appearance labels to Liquid Glass Style and Flotante;
  their persisted `liquidGlass` and `capsule` values remain unchanged.
- Removed the former vendored extractor and companion resolver runtimes.
  Catalog access, playback, and downloads now use an in-process modular Dart
  InnerTube architecture on every platform, with one shared resolver for
  playback and downloads.
- Added maintained client profiles with correctness-first routing, deep ranged
  media validation, health cooldowns, latency tracking, and automatic fallback.
- Added independent EJS `s`/`n` challenge solving and Web BotGuard PO-token
  support through an isolated headless system WebView, with no custom Kotlin
  extractor or bundled resolver executable.
- Added page-specific dynamic player bootstrap, three independently validated
  tokenless profiles, an EJS-backed embedded fallback, anti-bot visitor/player
  PO escalation, fail-closed integrity tokens, alternate coherent attestation,
  and capability-level EJS/WebPO circuit breaking.
- Added raw/tokenless and full resolved client matrices. Raw gated clients are
  now reported as skipped instead of failed, and every success requires a deep
  or end-of-file CDN range probe. Strict resolved runs isolate state and enforce
  success thresholds per profile with separate cold/warm latency reporting.
- Downloads now prefer audio-only InnerTube formats, retain a validated muxed
  `.mp4` only as the last resort, and use a resumable `dart:io` transfer with
  strong representation validators, bounded retries, safe partial files, and
  atomic promotion.
- Linux release automation now isolates Ubuntu package sources from unrelated
  runner feeds, declares libsecret for builds and installed packages, and
  extracts both DEB and RPM outputs to validate their complete payloads.

## 1.2.5+125 — updated 2026-08-22

### Added

- Optional YouTube Music account sign-in with an isolated browser, encrypted
  on-device session storage, account/channel selection, a Home avatar, and an
  explicit warning that the integration is unofficial and unaffiliated with
  Google. BStream never receives or stores the account password.
- Bidirectional local/YouTube Music playlist synchronization with stable IDs,
  occurrence-safe duplicates, private-by-default remote creation, three-way
  merging, bounded automatic retries, and explicit conflict review.
- A per-account first-sync confirmation keeps every local playlist untouched
  until the user explicitly chooses **Keep and sync**; choosing **Not now**
  performs no remote reads or writes and can be revisited from the account menu.
- Account-free Home personalization backed by qualified local listening
  history. BStream combines YouTube Music `/next`, related shelves, generated
  mixes, and exact artist pages into **Because you listened**, **Your mixes**,
  **New for you**, and **Discovery for you** sections.
- Persistent anonymous InnerTube visitor data, related-result caches, and an
  instant stale-while-revalidate Home feed so recommendations survive restarts
  while still refreshing in the background.
- Privacy controls to pause recommendation learning or clear listening signals
  and personalized caches without deleting downloads, favorites, or playlists.
- A bounded InnerTube retry policy, crash-safe download-directory migration
  journal, playback-history retention, and CI security/size gates for release
  artifacts and dependencies.

### Improved

- Synced playlists can retain remote songs without downloading them. Playback
  prefers an available download and falls back to the matching stream, while
  imported artwork and metadata remain visible offline when locally cached.
- Playlist rows show a compact cloud before the artist only when no usable
  downloaded audio exists; cached artwork and empty files do not count as a
  download.
- Removing a synchronized playlist is local-only by default; deleting it from
  YouTube Music requires a separate confirmation and an editable playlist from
  the active account. Ambiguous writes are never blindly repeated.
- YouTube Music artist browse identifiers now survive search, playback,
  downloads, database migrations, and app restarts, allowing new-release
  recommendations to use exact artist identities instead of name guesses.
- Listening history now qualifies a play only after 40 percent or 30 seconds,
  whichever comes first, and covers both remote streams and catalog-backed
  downloads without counting seeks or accidental taps.
- Personalized AutoMix cards now load their real YouTube Music radio queue,
  and recommendation shelves remain navigable with Previous/Next even when
  downloaded and streaming entries appear together or start with one item.
- Active streams now retry the complete `youtube_explode_dart` → yt-dlp chain
  twice with bounded backoff after transient connection loss. Duplicate player
  errors share one retry budget, user navigation cancels stale attempts, and a
  terminal TikTok LIVE request advances to the next ready item without looping.
- Player playback, queue navigation, retry, prefetch, history, and crossfade
  responsibilities are split into focused coordinators instead of one
  3,600-line controller. Stale queue work and native option races are now
  generation-aware.
- Optional native services initialize after the first frame and retry only the
  failed integration. Japanese romanization loads its dictionary lazily from a
  compressed asset and releases the expanded worker after an idle timeout.
- Android runtime yt-dlp updates are stable-channel by default and must match
  the official release checksum and the version reported by the executable;
  invalid copies fall back to the bundled verified binary.
- Backup restore validates entry counts, individual and expanded sizes,
  compression ratio, duplicate paths, manifest, and SQLite schema before
  replacing active data.

### Fixed

- Mobile Lyrics no longer duplicates the mini-player; its header artwork acts
  as Back and the larger Play/Pause control remains reachable at narrow widths.
- The mini-player stays attached to bottom navigation when the software
  keyboard opens instead of retaining an extra system-navigation inset.
- Back from a player opened through a notification or launcher entry now
  returns to Home instead of closing the application; Queue retains its own
  nested Back behavior.

### Initial 1.2.5 release — 2026-08-20

#### Added

- Dual-deck crossfade playback on Android and desktop with a persistent,
  accessible whole-second duration control from 1 through 15 seconds.
- Optional lyrics romanization that keeps each original line above a smaller
  transliteration. Japanese, Korean, Chinese, Cyrillic, Arabic, and Hebrew can
  be selected independently and are represented in the live settings preview.
- Android EJS challenge solving through the bundled QuickJS runtime, optional
  BotGuard WebView PO-token generation, and a shared Deno solver on desktop for
  reinforced `youtube_explode_dart` requests.
- Desktop Space-key Play/Pause handling for both player surfaces while leaving
  Search and other focused editable fields untouched.

#### Improved

- YouTube audio resolution now follows a deterministic client ladder, retries
  solver-dependent clients only when needed, validates the exact selected
  stream, and reports every attempted client when direct resolution fails.
- Downloads try all reinforced `youtube_explode_dart` candidates before a
  single serialized yt-dlp fallback. Resolution and transfers use bounded
  deadlines, clean partial files, retain native containers, and avoid falling
  back for local filesystem failures.
- CSV restoration processes up to three tracks concurrently while keeping
  playlist membership and source order deterministic, reusing existing files,
  honoring cancellation, and continuing past individual failures.
- Japanese romanization uses token boundaries instead of arbitrary character
  chunks; paired original and romanized lyrics remain scrollable without
  overflow on narrow displays and large text scales.
- Full and mini-player layouts are denser and more consistent across Android
  and desktop, with clearer primary controls, closer timeline labels, safe CJK
  metadata wrapping, and a neutral accent-tinted desktop mini-player surface
  independent of the full-player artwork background.
- Library overview cards use the same larger artwork geometry as track-detail
  rows, Settings cards share compact spacing and surfaces, and the Windows
  playback queue uses more of the available width.
- Search title changes and expandable Crossfade settings use bounded accessible
  transitions, including reduced-motion behavior without layout jumps.
- Android hides the desktop-only download-folder control. CSV export profiles
  present only their compatibility names: BStream Music, MetroList,
  Harmony/RiMusic, and Soundiiz.

#### Fixed

- Legacy no-animation lyrics preferences now migrate to Smooth, and the
  redundant play control was removed from the lyrics header on every platform.
- Crossfade preparation, promotion, seeks, pause/resume, Stop, disabling, and
  disposal are generation-aware so stale deck operations cannot replace the
  current song or leak a prepared player.
- Concurrent library downloads now coalesce identical tracks and publish one
  consistent local file instead of racing duplicate writes.
- Rapid tab changes no longer retain stale accessibility semantics nodes that
  could trigger Flutter AXTree update errors.
- Compact player artwork, multiline titles, timelines, and controls avoid the
  observed bottom and horizontal overflows on small Android screens.

## 1.2.4+124 — 2026-08-15

### Added

- Primary playback resolution and native-container downloads through
  `youtube_explode_dart`, with an explicit yt-dlp fallback for resolution,
  stream-validation, player-open, and download failures.
- Categorized InnerTube search for Songs, Videos, and Albums. Album, playlist,
  and mix results open a metadata and track-list page before playback creates
  the remote queue.
- Refreshable YouTube Music Home shelves with lazy collection lookups and
  bounded continuations of up to 100 detail tracks.
- CSV library import and export with BStream, MetroList, Harmony/RiMusic,
  Soundiiz, Exportify, and common title/artist/album/ISRC layouts. Imports are
  previewed, deduplicated, confirmed, and downloaded sequentially.
- Native Dart TikTok LIVE support on Android, Windows, Linux, and macOS. LIVE
  requests can play remotely without entering the Library or be downloaded and
  saved first through a persistent setting.
- Four persistent lyrics animation styles with alignment controls and an
  interactive preview.
- Mobile multi-selection for downloaded songs and playlist contents, including
  batch add, remove, and delete actions.
- Android ARMv7 release artifacts alongside ARMv8 and x86_64 on the existing
  Android 7.0 baseline.
- Song sharing from the full player with one canonical HTTPS link recognized
  by chat applications. YouTube Music is preferred for InnerTube catalog
  tracks, while generic video results retain a regular YouTube watch URL.

### Improved

- YouTube Explode now uses isolated, mutable client payloads and starts with a
  current VisionOS client plus watch-page context. The exact selected audio URL
  is verified with a bounded byte-range request before reaching the player.
- Audio selection prefers the default audio track and compatible M4A/AAC,
  while retaining WebM/Opus and other available audio-only containers as
  fallbacks without transcoding.
- yt-dlp fallback playback uses bounded managed downloads, strict cache limits,
  latest-request-wins cancellation, inactivity and total deadlines, and active
  source protection during hand-off.
- Playback opens, errors, queue mutations, and source changes are generation
  aware on just_audio and MediaKit, preventing stale operations from replacing
  or blocking the current song.
- Search categories load on demand; yt-dlp discovery fallback is represented as
  Videos only. Search returns up to 20 results, and empty tabs disappear when
  the query is cleared.
- Song, Video, and Album search categories now use a short accessible
  cross-fade, while album, playlist, and mix details reuse their artwork as a
  bounded, contrast-safe blurred header background.
- Remote track rows in Search and album, playlist, and mix details now expose
  Play/Pause plus More actions for Download and Add to playlist without
  forcing the full player open.
- Home hides empty Recently played and local Playlist sections and can refresh
  remote recommendations without hiding existing local content.
- Settings uses denser shared cards, a language selection dialog, grouped
  Import and Export actions, persistent LIVE storage behavior, an Application
  information entry with an organized About detail for version, support, and
  the official GitHub repository, and eighteen accent palettes including Brown
  in place of Amber.
- Library, Home, Search, mini-player, and full-player layouts now use bounded
  artwork decoding, lazy lists, 48 dp controls, and adaptive measurements for
  320 x 568 displays at up to 300% text scaling.
- Download identity, coalescing, partial-file publication, progress, and
  rollback now remain consistent across search, playback, playlists,
  favorites, CSV imports, and LIVE requests.
- TikTok LIVE now filters ordinary chat before decoding full viewer profiles,
  acknowledges busy WebSocket batches before routing events, and resolves up
  to three music requests concurrently while committing the queue in original
  command order. A bounded search deadline prevents one stalled lookup from
  blocking the entire queue without cutting off an active download.
- Backup, restore, downloads, and migration share an operation coordinator so
  destructive storage work waits for active library commits.
- Final Android yt-dlp failures show the useful multiline extractor message
  directly instead of leading with the Java exception wrapper.
- Desktop installers no longer bundle the obsolete Python TikTok LIVE bridge;
  release validation rejects stale bridge artifacts and verifies all Android
  ABIs and bundled yt-dlp resources.
- Android and desktop keep up to three upcoming remote tracks prepared without
  restarting the current item; Android uses a rolling native media queue.
- Desktop remote playback uses a collision-resistant 12-hour application-cache
  LRU with 24-file, 256 MiB total, and 128 MiB per-track limits.
- Search artwork, lyrics, and player typography scale more consistently across
  compact and wide surfaces, while content and controls retain subtle
  accent-aware contrast in light and dark themes.

### Fixed

- Fixed an iOS Explode attempt that always failed when the package tried to add
  `visitorData` to an immutable nested payload.
- Fixed Quick picks without catalog duration losing the duration detected by
  ExoPlayer, which left the timeline at `--:--` and disabled seeking.
- Fixed manifests being accepted after validating a different stream than the
  AAC/WebM URL actually selected for playback.
- Fixed late backend errors, reversed asynchronous opens, and queue updates
  being attributed to a newer track.
- Fixed managed fallback pruning that could remove the source still being
  played while preparing its replacement.
- Fixed concurrent desktop cache publishers producing inconsistent entries for
  the same source across processes.
- Fixed duplicate local filenames and IDs for distinct tracks sharing artist
  and title metadata.
- Fixed failed database persistence leaving newly downloaded audio or thumbnail
  artifacts behind.
- Fixed player, timeline, mini-player, navigation, and LIVE queue overflows on
  narrow windows and large accessibility text sizes.

## 1.2.3+123 — 2026-08-09

### Added

- Android `Open with` support for local audio, including a folder-backed queue
  when media-library access and provider metadata are available.
- System, Light, and Dark themes with nine persistent accent palettes.
- Long-press queue reordering that preserves the active track and synchronizes
  Android's native media queue.
- Controlled preloading of only the next remote track.
- Song-count and total-duration summaries for playlists and downloaded songs.
- An inline search clear button that appears only while the field has text.
- A localized support section in Settings with a direct Ko-fi contribution
  link; the app remains free.

### Improved

- Unified high-quality artwork selection and proportional cropping across
  search, playback, playlists, downloads, and older YouTube thumbnails.
- Search now returns up to 15 results on Android and desktop.
- Accent-aware gradients, tabs, progress bars, lyrics, cards, menus, and player
  controls in both light and dark themes.
- Android remote playback with earlier source validation, preserved request
  headers, selective extractor updates, one retry, clearer HTTP/format errors,
  and restoration of the bundled extractor after a failed update retry.
- Android APK builds now bundle checksum-verified stable yt-dlp `2026.07.04`,
  matching the desktop release version. Existing installations migrate older
  bundled copies while preserving an equal or newer downloaded update.
- Long-session resource use with bounded artwork, thumbnail, remote-audio, and
  LRCLIB caches, request limits, and reduced position-update work.
- Backup restore validation for manifests, archive paths and limits, SQLite
  integrity, schema, and version, followed by staged activation and rollback.
- Recent playback retains its playlist context and queue changes remain aligned
  with native media controls.
- Release automation runs formatting, analysis, and tests before packaging and
  verifies the yt-dlp resource inside both Android APKs.

### Fixed

- Cancelling the custom sleep-timer dialog no longer raises an error.
- Artwork no longer changes crop or stretches after remote extraction or after
  saving a previously played track.
- Light-theme player buttons, contextual menus, lyrics controls, translucent
  surfaces, and accent contrast use theme-appropriate colors.
- The download status strip above the mini player was removed in favor of the
  integrated progress presentation.
- Back-button sizing, playlist navigation, old-thumbnail fallbacks, and several
  player layout inconsistencies were corrected.
