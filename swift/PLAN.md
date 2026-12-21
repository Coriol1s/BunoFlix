# Navigator native apps plan

Status as of 2026-12-08. Branch `native-apple-prototype`.

## 1. Goal and decision

Navigator moves from the Expo React Native app in `mobile/` to native apps.

- Now: one Swift and SwiftUI app for iPhone, iPad and Apple TV.
- Later: one Kotlin and Jetpack Compose app for Android phones and Android TV.
- Main reason: iPad rotation and Stage Manager resizing must re-layout smoothly during the system animation. The React Native app does not do this.
- The prototype in `apple/` proves the layout path on iPad and plays video from a Jellyfin server.
- Target: the native app matches the Expo app screen for screen and feels the same. That covers Continue Watching cards and menus, blurs and Liquid Glass, the season menu, rubber banding, AetherEngine playback, scrub thumbnails and the rest of section 5. Phases set the order, not the scope.
- `mobile/` and `desktop/` stay as they are until the native app reaches parity.

## 2. Architecture

### Targets

| Part | Path | Role |
|---|---|---|
| App target | `apple/Navigator` (scheme `Navigator`) | One multiplatform SwiftUI target. iOS, iPadOS and tvOS. All UI. |
| NavigatorKit | `apple/Packages/NavigatorKit` | Swift package. Models, Jellyfin API, session, app state. No UI. |
| UI tests | `apple/NavigatorUITests` | XCUITest for window resizing. |
| Maestro flows | `apple/maestro` | Sign-in, rotation and playback flows. |

Build settings today: `SUPPORTED_PLATFORMS` covers iphoneos and appletvos, `TARGETED_DEVICE_FAMILY = 1,2,3`, deployment target iOS 18 and tvOS 18. NavigatorKit also declares macOS 15 so `swift test` runs on the Mac.

### Layout from window size

- `LayoutMetrics` (`Navigator/LayoutMetrics.swift`) takes the size SwiftUI hands the view. It derives gutters, hero height, poster and card widths and logo size from that size.
- It never reads device idiom or orientation. Rotation, Stage Manager, Split View and iPhone all take the same path.
- Breakpoints follow `mobile/DESIGN.md`: 16 point gutters below 600 points, 24 below 1000, 32 above. Wide hero layout from 768 points.
- tvOS uses fixed TV values behind `LayoutMetrics.isTV`.
- Rule for new screens: read size from `GeometryReader` or `onGeometryChange` at the screen root, pass `LayoutMetrics` down, and keep scroll position and selection in state that survives a size change.

### What lives where

| Concern | Today | Target |
|---|---|---|
| Models (`MediaItem`, `ImageRef`, `HomeContent`) | NavigatorKit | NavigatorKit |
| Jellyfin calls (`JellyfinService`) | NavigatorKit | NavigatorKit |
| Session and Keychain (`KeychainStore`, `AppModel`) | NavigatorKit | NavigatorKit |
| Server address candidates (`ServerAddress`) | NavigatorKit | NavigatorKit |
| Home layout rules (`HomeLayout`) | NavigatorKit | NavigatorKit |
| Persistence (Home and title cache, library index) | none | NavigatorKit |
| Playback state (resume, reporting, track choice) | NavigatorKit (`PlaybackSession`, `PlaybackReportSchedule`) | NavigatorKit |
| Settings (appearance, haptics, subtitle style) | none | NavigatorKit, read by the app |
| `PlayerEngine` protocol, AetherEngine and AVPlayer adapters | NavigatorPlayer package | NavigatorPlayer package |
| Player chrome, gestures, drawer, subtitles | `Navigator/Player/` | app target |
| Screens, focus, gestures, haptics | app target | app target |

Platform UI stays in the app target:

- `#if os(tvOS)` for TV-only code, such as `onExitCommand` in `PlayerScreen`.
- tvOS uses the focus engine: `focusable`, `@FocusState`, `focusSection`, button styles that lift on focus. No touch gestures.
- iOS-only items (status bar, haptics, PiP flags, orientation) sit behind `#if os(iOS)`.
- Keep shared views small so most `#if` blocks stay at the edges.

## 3. API layer

### Decision: jellyfin-sdk-swift behind `JellyfinService`

Facts verified 2026-12-08:

| Item | Value |
|---|---|
| License | MPL-2.0 |
| Tags | up to 3.4.0; release 3.3.0 on 2026-10-02 |
| Last commit | 2026-11-29 |
| Generated from | Jellyfin server OpenAPI 12.1 |
| Platforms | iOS 16, tvOS 16, macOS 13 |
| Dependencies | kean/Get, swift-nio-transport-services (pulls swift-nio; used for the WebSocket) |
| Users | Swiftfin 1.7.1 depends on it |
| Prototype | pinned `exact: "3.4.0"`, works against server 12.4.0 at demo.jellyfin.org/stable |

- Use it. It saves hand-writing hundreds of DTOs and tracks the server API.
- Wrap it. Screens import NavigatorKit only, never `JellyfinAPI`. `JellyfinService` maps `BaseItemDto` to `MediaItem` and owns errors.
- Cost: swift-nio adds build time and binary size. Accept it for now. If it hurts, vendor only the generated models and paths.

### Behavior already in the prototype

- Server discovery: a bare host tries HTTPS, then HTTP, then HTTP on port 8096. A typed scheme or port is used as given (`ServerAddress.swift`). This matches the mobile app (`mobile/lib/jellyfin-api.ts`, `jellyfinServerCandidates`).
- Each candidate is probed with `GetPublicSystemInfo` before sign-in.
- Session (server, user, token, device ID) lives in the Keychain (`KeychainStore.swift`). The device ID is stable per install.
- Device profile: `avPlayerProfile` direct-plays MP4, M4V and MOV with H.264 or HEVC. Everything else gets an HLS transcode (HEVC or H.264, AAC, AC-3 or E-AC-3, up to 6 channels). Each engine will supply its own profile.
- Image URLs are sized by `maxWidth` and need no token.
- Quick Connect: sign in with a code (`JellyfinService+QuickConnect.swift`, rules in `QuickConnect.swift`), and authorize another device from Settings.

### Not built yet

- Mark played, remove from Continue Watching, favorites.
- Search, library browsing, people.
- Multiple servers or users.

## 4. Player engine

### Options

| Engine | License | Platforms | Strengths | Risks |
|---|---|---|---|---|
| AetherEngine 7.79.1 (2026-12-07) | LGPL-3.0 with App Store exception; FFmpeg as dynamic LGPL frameworks | iOS 18, tvOS 18, macOS 15, visionOS; Swift 6.4 and Xcode 27 | FFmpeg demux; AVPlayer and VideoToolbox native route plus software decode; MKV, WebM, TS; AV1, VP9, HEVC; HDR10, HDR10+, HLG, Dolby Vision 5 and 8; text subs incl. ASS/SSA via `subtitleCues`; PGS and DVB bitmap subs; Atmos, TrueHD, DTS:X behind traits | One main maintainer (200 commits), 176 open issues, fast releases, host must render subtitles and own all UI |
| AVPlayer | system | all | Free PiP, AirPlay, system controls, Siri Remote scrubbing | MP4/MOV/HLS only; most MKV needs a server transcode |
| mpv via LePips/MPVUI | MIT wrapper, mpv LGPL/GPL | iOS, tvOS | Plays nearly anything; Swiftfin uses it | New code path for Navigator; larger binary |

Context:

- Navigator already ships AetherEngine. The iOS app pins 7.76.0 (`mobile/plugins/with-aether-engine.js`) and wraps it in an Expo view (`mobile/native/aether/NavigatorAether.swift`). The desktop app uses it too (`desktop/macos/aether`).
- The engine calls in `NavigatorAether.swift` carry over almost as is: `AetherEngine()`, `bind(view:)`, `LoadOptions`, `seekEvents`, audio and subtitle tracks, `subtitleCues`, thumbnails. The Expo Module wrapper does not.
- Swiftfin 1.7.0 and 1.7.1 (November 2026, MPL-2.0) use AVPlayer and mpv through MPVUI. Swiftfin moved from VLCKit to SwiftVLC and then to mpv. 1.7.1 has no VLC dependency.

### Decision

1. AetherEngine is the primary engine. It keeps one engine across mobile, desktop and the new app, runs on tvOS, and covers MKV, ASS and HDR.
2. AVPlayer stays as a fallback. `PlayerModel` opens AetherEngine first and falls back to AVPlayer on the server's HLS when AetherEngine fails to load.
3. mpv through MPVUI is the option to evaluate if AetherEngine stalls.

### `PlayerEngine` protocol

A small `Observable` protocol in the NavigatorPlayer package (`PlayerEngine.swift`) so screens and tests do not depend on one engine:

- `load(_:)`, `play()`, `pause()`, `seek(to:)`, `setRate(_:)`, `stop()`
- observed `status`, `position`, `duration`, `buffered`, `hasFirstFrame`, `isBuffering`, `rate`
- `audioTracks`, `subtitleTracks`, `selectAudioTrack(_:)`, `selectSubtitleTrack(_:)`
- `subtitleText` and `subtitleBitmaps` for host-drawn subtitles
- `chapters`, `videoFit`, `thumbnail(at:maxWidth:)` and `prewarmThumbnails()` for scrub and chapter previews when the origin cannot be read
- `makeVideoView()`, `pictureRect(in:)` and the Picture in Picture hooks
- `client` (a NavigatorKit `PlaybackClient`) picks the device profile, so the server knows what the engine plays

Scrub and chapter previews come first from `OriginPreviewSession`, which reads keyframes from the file's origin with HTTP range requests and decodes them in hardware, as the mobile and desktop apps do. It needs no engine, so it works the same under AetherEngine and AVPlayer.

Pure rules (timeline math, clocks, layout metrics, track names, WebVTT, preview planning) live in `NavigatorPlayerCore`, which has no engine dependency and carries the unit tests. The player chrome is Navigator's own on every platform, including tvOS.

## 5. Feature inventory and parity phases

Sources: `mobile/DESIGN.md`, `mobile/MOBILE-ROADMAP.md`, `mobile/app/`, `mobile/lib/`, `mobile/components/`. The mobile app has three tabs: Home, Search, Settings. It has no downloads and no library browsing tab.

### Phase 1: prototype (done)

| Feature | Prototype file |
|---|---|
| Sign-in with server discovery and Keychain session | `SignInView.swift`, `JellyfinService.swift`, `KeychainStore.swift` |
| Home hero carousel; movies and shows take turns | `HeroCarousel.swift`, `HomeLayout.swift` |
| Rails: Continue Watching, recent movies, recent shows | `HomeView.swift` |
| Title page with Play and overview | `TitleView.swift` |
| Series Play picks the first unwatched episode | `JellyfinService.playTarget` |
| AVPlayer playback with resume start and PiP flag | `PlayerView.swift`, since replaced by `Navigator/Player/` |
| Rotation and window resize re-layout | `LayoutMetrics.swift` |
| Sign out | `HomeView.swift` |

### Phase 2: core parity

Goal: a Jellyfin user can browse, pick an episode, and watch with correct resume.

Done: playback reporting, AetherEngine behind `PlayerEngine`, the player chrome, the loading state, track selection, host-drawn subtitles, external VTT subtitles and phones in landscape inside the player. Version choice has its API: `JellyfinService.mediaVersions(for:)` lists the versions and `PlaybackController.play(_:mediaSourceID:)` plays one; the picker belongs to the title page. Also done ahead of their phases: chapters drawer and notches, scrub previews and the speed menu (Phase 3), Picture in Picture with AetherEngine and Now Playing (Phase 4).

| Feature | Mobile source |
|---|---|
| Playback reporting start, progress, stopped | `lib/jellyfin-api.ts`, `lib/jellyfin-session.ts` |
| AetherEngine behind `PlayerEngine` | `native/aether/NavigatorAether.swift` |
| Player chrome: close, title lines, pill timeline, play and skip | `components/playback/player-overlay.tsx`, `player-timeline.tsx` |
| Loading state with backdrop and wordmark before the first frame | `DESIGN.md`, Video player |
| Audio and subtitle track selection, language names | `aether-track-controls.tsx`, `lib/player-track-language.ts` |
| Text subtitles drawn by the host with the web style | `player-subtitle-text.tsx`, `lib/player-subtitle-style.ts` |
| External text subtitles as VTT | `jellyfinStreamChoices` in `lib/jellyfin-api.ts` |
| Version choice when an item has several media sources | `components/details/stream-selector.tsx`, `technicalLine` |
| Series page: season menu and episode rail | `components/details/season-menu.tsx`, `episode-rail.tsx` |
| Episode route and deep link | `app/series/[id]/[season]/[episode].tsx` |
| Continue Watching card menu: Resume, Play, Remove | `lib/card-menu.ts` |
| Time left labels, spoken form for VoiceOver | `lib/time-left.ts` |
| Search with filters and adaptive grid | `app/(tabs)/search.tsx`, `components/search/`, `lib/search-presentation.ts` |
| Tab shell: Home, Search, Settings | `app/(tabs)/_layout.tsx` |
| Settings: Jellyfin account, sign out | `components/settings/jellyfin-settings.tsx` |
| Phones portrait only except the player; tablets any orientation | `lib/app-orientation-policy.ts` |
| Home and title cache for fast launch | `lib/home-startup-cache-core.ts`, `lib/title-cache.ts` |

### Phase 3: full parity

| Feature | Mobile source |
|---|---|
| Chapters drawer and chapter notches on the timeline | `components/playback/use-chapter-previews.ts`, `lib/chapter-previews.ts` |
| Scrub previews from engine thumbnails | `lib/scrub-preview.ts`, `lib/player-scrub-clock.ts` |
| Playback speed menu | `components/playback/player-speed-menu.tsx` |
| Cast rail | `lib/cast-credits.ts` |
| Related titles | `components/details/related-title-sections.tsx` |
| Ratings and certification badges, network credits and logos | `content-rating-badge.tsx`, `rotten-tomatoes-rating-badge.tsx`, `lib/network-logos.ts` |
| Like this title | `components/details/detail-actions.tsx` |
| Library discovery rows filtered to titles the server has | `libraryDiscoverySections` in `lib/jellyfin-home.ts` |
| Appearance: system, light, dark | `lib/appearance-preference.ts` |
| Haptic feedback setting and selection ticks | `lib/haptic-preference.ts`, `lib/haptics.ts` |
| Liquid Glass with Reduce Transparency fallback | `lib/liquid-glass-preference.ts` |
| Zoom transition from cards to title pages | `DESIGN.md`, Native navigation |
| Hero elastic stretch at the top and finger-linked crossfade | `DESIGN.md`, Home |
| Progressive artwork reveal and logo fitting | `lib/progressive-artwork.ts`, `lib/wordmark-alpha.ts` |
| Open source licenses screen | `app/licenses/`, `lib/open-source-licenses.json` |
| App icon from `assets/icons/apple/Navigator.icon` | `DESIGN.md`, App icon |
| Accessibility pass: VoiceOver labels, Dynamic Type, Reduce Motion | `MOBILE-ROADMAP.md`, batch 8 |

Leave out the developer screens (`design-system`, `playback-lab`, `preview-bench`, `artwork-benchmark`). Use SwiftUI previews instead.

### Phase 4: platform extras

| Feature | Platform |
|---|---|
| Focus engine for every screen, Siri Remote scrubbing, Menu button back | tvOS |
| Top Shelf extension with Continue Watching | tvOS |
| Picture in Picture with AetherEngine (AVPlayer has it today) | iOS, iPadOS |
| Now Playing info and remote commands | iOS, tvOS |
| AirPlay | iOS |
| Keyboard shortcuts and pointer hover | iPadOS |
| Several windows on iPad | iPadOS |
| HDR and Dolby Vision checks on hardware | all |

### Open scope question: the full build

The mobile app has two builds (`mobile/lib/distribution.ts`):

- `store`: App Store and Play Store. Jellyfin is the only playback source.
- `full`: sideloaded. Stremio sign-in and add-on streams (`lib/stream-session.ts`, `lib/stream-api.ts`, `components/settings/account-settings.tsx`).

Both builds also use public metadata services. Home discovery rows come from Cinemeta (`lib/home-api.ts`), Search uses Cinemeta or TMDB (`searchTitleType`), and title details can merge TMDB data (`lib/metadata-api.ts`, `components/settings/metadata-settings.tsx`). The store build matches those titles to the library by IMDb ID (`lib/jellyfin-session.ts`).

Decision (owner, 2026-12-08): match the store build first, including Cinemeta and TMDB for discovery rows, search and metadata. The Stremio full build comes later as a separate step.

## 6. Android

One Kotlin and Jetpack Compose app for phones and Android TV. Start after the Apple app reaches Phase 2.

| Item | Choice |
|---|---|
| API | jellyfin-sdk-kotlin v1.9.4 (2026-10-26), LGPL-3.0 |
| Player | Media3 stable 1.11.1 (1.12.0-rc01 is out): exoplayer, exoplayer-hls, okhttp datasource, media3-session |
| Audio decoding | Jellyfin FFmpeg decoder, jellyfin-androidx-media (GPL-3.0); the mobile app already uses it (`mobile/docs/playback.md`) |
| Reference | Jellyfin's own Android TV app (GPL-2.0) uses jellyfin-sdk 1.8.12 and Media3 1.11.1 with the same modules |
| Layout | Window size classes (compact below 600dp, medium, expanded from 840dp), never device type |
| TV | Compose for TV with focus, one app with a leanback launcher entry |

Shared with the Apple app:

- The same screen inventory and phases as section 5.
- Design tokens: spacing, gutters, type roles, colors. Keep them in one table both apps copy from.
- The same accessibility identifiers (Compose `testTag`), so the Maestro flows run on both.

## 7. Testing

### Unit tests

- `cd apple/Packages/NavigatorKit && swift test` runs 8 tests: server address candidates, hero ordering, episode code and time left.
- `NAVIGATOR_LIVE_DEMO=1 swift test` also signs in to the demo server, loads Home and resolves a playback URL (`DemoServerTests.swift`).
- Add tests in NavigatorKit for every mapping and rule. Keep views thin.

### Maestro

Maestro drives native apps. Flows in `apple/maestro`, app ID `app.navigator.apple.prototype`:

| Flow | Checks |
|---|---|
| `sign-in-demo.yaml` | Sign-in form reaches Home |
| `rotate-home.yaml` | Home survives landscape and back |
| `rotate-hero-page.yaml` | Third hero page stays selected across turns |
| `title-rotate.yaml` | Title page survives turns |
| `play-title.yaml` | Title page Play opens the player; clock screenshots ten seconds apart |
| `player-controls.yaml` | The clock advances, chrome comes back on a tap and the tracks drawer opens and closes (iPhone landscape) |

Accessibility identifiers in place:

| Screen | Identifiers |
|---|---|
| Sign-in | `sign-in-address`, `sign-in-username`, `sign-in-password`, `sign-in-submit`, `sign-in-error` |
| Home | `home`, `home-hero`, `hero-view-<id>`, `hero-play-<id>`, `hero-dots`, `rail-continue`, `rail-movies`, `rail-shows`, `poster-<id>`, `continue-<id>`, `sign-out` |
| Title | `title-<id>`, `title-play`, `title-overview` |
| Player | `player`, `player-video`, `player-close`, `player-play-pause`, `player-back-10`, `player-forward-10`, `player-timeline`, `player-elapsed`, `player-remaining`, `player-tracks`, `player-chapters`, `player-speed`, `player-fit`, `player-pip`, `player-title`, `player-metadata`, `player-loading`, `player-first-frame`, `player-progressed`, `player-scrub-preview`, `player-subtitle`, `player-drawer-tracks`, `player-drawer-chapters`; full list in `README.md` |

Every new control gets an identifier before its flow is written.

### Window resizing

- Maestro swipes cannot grab the iPad window resize grabber. They scroll the page.
- `WindowResizeUITests` uses XCUITest `press(forDuration:thenDragTo:)` on the bottom-trailing grabber.
- It needs Settings > Multitasking set to Windowed Apps or Stage Manager on the simulator.
- `testHomeFollowsWindowResize` shrinks and grows the window on Home. `testHeroPageSurvivesWindowResize` pages the hero to its third title first and asserts the same slide stays whole at each size.

### Smoothness

- Record the simulator with `xcrun simctl io <udid> recordVideo` during a rotation or resize.
- Measure per-frame differences with ffmpeg. A smooth run changes during the system animation and is still after it. A late jump shows as a spike after the animation ends.

### Test data

Automated checks use the public demo server: demo.jellyfin.org/stable, user `demo`, empty password. It resets daily at 06:00 ET. Its titles are MP4 with H.264 and AAC only, so Matroska, HEVC, Dolby Vision, several tracks, subtitles and chapters were checked by hand on a private server of the owner's (`sign-in-server.yaml`).

## 8. Verified so far

- Rotation on Home, on a paged hero (third title) and on the title page re-layouts during the system rotation animation. Nothing settles afterwards.
- Window resize from 1032x1376 to 375x685 and back re-layouts live during the drag. No jump after release.
- With the hero paged to its third title, the same resize keeps that title whole and selected. No frame lands between pages.
- The compact hero at 375 points lays out correctly.
- Native player with AetherEngine on the iPhone 17 Pro simulator, then one pass on an iPad Air 11-inch (M4) simulator (2026-12-09):
  - On the owner's server, F1 (2025), a 4K Dolby Vision Matroska file with TrueHD and about 50 media sources, direct plays from the first source. Severance S1E1 (1080p H.264, DTS) plays with its episode line.
  - Scrub previews read from the origin: a far drag on F1 shows the frame at 2:04:12 within about 2 seconds. Chapter thumbnails fill for every Severance chapter.
  - Embedded SRT (two F1 tracks, one Severance track), external WebVTT and PGS subtitles draw. Audio switching, the chapters drawer and chapter jumps work.
  - On the demo server, `testClockAdvancesAndScrubSeeks`, `testPlaysRequestedItem` and `testSeekThenCloseReportsProgress` pass. After the close test the server's resume list has Dracula at 2233 of 4466 seconds, the point the test seeked to.
  - Close returns to the title page, and Home shows Continue Watching after the reload. Close used to activate across the whole top bar, because SwiftUI merged the bar's spacers into its accessibility frame; the bar is now an accessibility container.
  - On the iPad, F1 and Severance S1E1 pass `testPlaysRequestedItem`: subtitles draw, the tracks and chapters drawers open with chapter thumbnails, and a far scrub shows its preview before the seek lands.
  - `player-controls.yaml` stalled on the demo server after the first frame. The demo was serving about 120 KB/s, below Dracula's bitrate; the XCUITests with the same steps passed just before.
- tvOS builds for `generic/platform=tvOS Simulator`. No tvOS simulator runtime is installed, so focus and Siri Remote behavior are unverified.

## 9. Open risks and questions

| Item | Notes |
|---|---|
| tvOS runtime missing | Owner decision 2026-12-08: Apple TV is not a focus yet. Keep tvOS compiling. Install the runtime before any tvOS UI work. |
| AetherEngine has one main maintainer | Keep `PlayerEngine` thin and the AVPlayer fallback working. Pin exact versions. Evaluate MPVUI if it stalls. |
| LGPL in a GPL-3.0 app | AetherEngine and FFmpeg ship as dynamic frameworks. Keep their notices in the licenses screen. Owner to confirm the obligations. |
| App Store review of a GPL-3.0 app | Open question for the owner. This plan gives no legal advice. |
| swift-nio from jellyfin-sdk-swift | Build time and size. Revisit if it hurts. |
| Full build scope | Stremio, Cinemeta and TMDB. See section 5. |
| Hand-written `project.pbxproj` | Fine for now. Move to XcodeGen or Tuist if merges or new targets get painful. |
| iPhone layout partly checked | The player runs on iPhone in landscape and phones stay portrait outside it. Home and the title page still need a compact pass. |
| Engine versions | AetherEngine 7.79.1 builds with Xcode 27.2 and Swift 6.4.2. NavigatorKit and NavigatorPlayer use tools version 6.1. Bump the exact pin on purpose and rerun the player checks. |
| Demo server media | Every demo title is MP4 with H.264 and AAC and no subtitles, chapters or second audio track. Those paths were checked by hand on the owner's server; automated runs cover them only through unit tests. |
| Demo server throughput | At times the demo serves about 120 KB/s, less than its titles need, so playback stalls and timed checks fail. Rerun later rather than raising timeouts further. |
| Simulator decoding | On the simulator AetherEngine decodes video in software. Hardware decoding and 4K Dolby Vision output need a device check. |

## 10. Next steps

1. Run the existing flows on an iPhone simulator and fix compact layout on Home and the title page.
2. Install a tvOS runtime and check focus on Home, title page and player.
3. Check the player on a device: hardware decoding, Dolby Vision output, Picture in Picture and AirPlay.
4. Build the series page with the season menu and episode rail.
5. Add the tab shell, Search and Settings.
6. Get the owner's answer on the full build and on App Store licensing.
7. Start the Android app once Phase 2 passes on iPhone, iPad and Apple TV.
