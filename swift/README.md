# Navigator for Apple (prototype)

A SwiftUI prototype of Navigator for iPhone, iPad and Apple TV. It signs in to a Jellyfin server, shows Home, and plays video. The migration plan is in [PLAN.md](PLAN.md).

The Kotlin app in [`../android`](../android) ports this app. Feature parity between the two is tracked in [`../parity`](../parity/README.md). Run `python3 scripts/parity.py check` from the repository root before you commit, and end a commit that changes only `apple/` with a `Parity:` trailer.

## Layout

| Path | What it holds |
| --- | --- |
| `Navigator/` | One multiplatform SwiftUI app target for iPhone, iPad and Apple TV |
| `Navigator.xcodeproj` | Hand-written project with synchronized folders. Scheme `Navigator`, bundle id `app.navigator.apple.prototype` |
| `Navigator/Player/` | The player screen and chrome: timeline, drawer, speed menu, subtitles, loading view, PiP, orientation |
| `Packages/NavigatorKit/` | Swift package: Jellyfin sign-in (jellyfin-sdk-swift 3.4.0), Keychain session, Home data, playback sessions and reporting |
| `Packages/NavigatorPlayer/` | Swift package: the `PlayerEngine` protocol, the AetherEngine and AVPlayer adapters, preview loaders, and `NavigatorPlayerCore` (clock, timeline, layout, track names, subtitle rules) |
| `NavigatorUITests/` | XCUITest target with `WindowResizeUITests` and `PlayerUITests` |
| `Navigator/Library/` | The Library tab: the paged grid, its cells and image loader, the letter index, view options and filters, and the debug fake library |
| `maestro/` | Maestro flows: `sign-in-demo`, `rotate-home`, `rotate-hero-page`, `title-rotate`, `play-title`, `player-controls`, `skip-intro`, `up-next`. Settings flows open Settings with `account-button` |

## Requirements

- Xcode 27.2 and Swift 6.4.
- For tvOS simulators, install the runtime with `xcodebuild -downloadPlatform tvOS`. Without it, the tvOS build still succeeds against `generic/platform=tvOS Simulator`.
- For Maestro, a JDK (Java 17 or newer).

## Unit tests

```sh
cd apple/Packages/NavigatorKit
swift test                          # offline unit tests
NAVIGATOR_LIVE_DEMO=1 swift test    # also runs live tests against the demo server

cd apple/Packages/NavigatorPlayer
swift test                          # NavigatorPlayerCore rules; builds AetherEngine for macOS
```

## Build and run on an iPad simulator

List devices and pick a UDID:

```sh
xcrun simctl list devices available
```

Build, install and launch:

```sh
xcodebuild -project apple/Navigator.xcodeproj -scheme Navigator \
  -destination 'id=<udid>' -derivedDataPath <dir> build
xcrun simctl install <udid> <dir>/Build/Products/Debug-iphonesimulator/Navigator.app
xcrun simctl launch <udid> app.navigator.apple.prototype
```

The `Debug-iphonesimulator` path is the default Xcode layout. The project does not override it.

## Build for Apple TV

```sh
xcodebuild -project apple/Navigator.xcodeproj -scheme Navigator \
  -destination 'generic/platform=tvOS Simulator' -derivedDataPath <dir> build
```

## Player

The player is Navigator's own chrome over AetherEngine, ported from the Expo player in `mobile/components/playback/`.

- Engine: AetherEngine 7.79.1, pinned exactly in `Packages/NavigatorPlayer/Package.swift`, with its default traits only. The TrueHD and DTS:X height-channel traits and the Dolby Vision FEL traits stay off; they may need patent licences. AetherEngine is LGPL-3.0 with an App Store exception, and FFmpeg ships as dynamic LGPL frameworks. Their notices belong in the licenses screen.
- Like the mobile app, the engine direct-plays `/Videos/{id}/stream?static=true` with the token in an `Authorization` header and reports start, progress every 15 seconds, pause changes and stop. If AetherEngine cannot open a stream, the player falls back once to AVPlayer with the server's HLS transcode.
- A title with several versions plays the server's first one unless a version is chosen. `JellyfinService.mediaVersions(for:)` lists them (one PlaybackInfo call, server order, unnamed sources dropped), and `PlaybackController.play(_:mediaSourceID:)` opens the player on one. The version picker belongs to the title page.
- Seek bar and chapter previews read keyframes straight from the file's origin with HTTP range requests, as the mobile and desktop apps do (`OriginPreviewSession`, around a copy of `mobile/native/preview/KeyframePreviewer.swift`). The reader opens after the first frame, follows a media server's redirect without passing its credentials to another host, and fills a background grid of stills while playback has at least 10 seconds buffered. When the origin cannot be read (HLS, another container, a codec the device cannot decode), AetherEngine's own thumbnails answer instead.
- Text subtitles are drawn by the host in the web style; picture subtitles (PGS, DVB) are placed in the picture. Subtitles do not show in Picture in Picture.
- Phones turn to landscape in the player and stay portrait elsewhere (`Player/PlayerOrientation.swift`, which also supplies the app delegate). The iPhone orientation keys in the project include landscape for this.
- Icons go through `PlayerIcon` in `Player/PlayerIcons.swift`, one case per Lucide icon with its mobile size and stroke. Text goes through `PlayerFont` in `Player/PlayerStyle.swift`, one case per mobile text style. Both are single switch points for the shared Lucide and type components.
- The language flags in `Player/PlayerFlags.xcassets` are Circle Flags (MIT), copied from the mobile app; see `Player/PlayerFlags-LICENSE.txt`.
- The simulator build excludes x86_64, because AetherEngine's LibDovi ships an arm64-only simulator library.
- Debug builds can open the player straight from launch arguments once signed in, for titles that are not on Home: `-NavigatorPlayItemID <id>` and optionally `-NavigatorPlayMediaSourceID <source id>` (`Player/PlayerLaunchHook.swift`). Release builds ignore them.
- Two more Debug arguments test skip segments and the next episode:
  - `-NavigatorFakeSegments "intro:5-40,credits:-60"` replaces the item's skip segments. Each entry is `kind:start-end` in seconds. A negative start counts from the end, and an empty end means the end of the item (`credits:-90--30` ends 30 seconds before it). The kinds are `intro`, `recap`, `credits` (or `outro`), `preview` and `ad`.
  - `-NavigatorPlayStart <seconds>` starts the `-NavigatorPlayItemID` item at a fixed position, which ignores the shared demo account's resume point. Use `end-75` to start 75 seconds before the end. A value cannot start with `-`, because the argument parser reads it as a new flag.

## Quick Connect

When the typed server has Quick Connect on, the sign-in form offers Use Quick Connect. It shows a 6-digit code, checks every 1.5 seconds until a signed-in device approves it, and then saves the session as password sign-in does. Signed in, Settings has Authorize a device, which approves another device's code. The rules (code format, polling, error mapping) are in `QuickConnect.swift` in NavigatorKit. The demo server has Quick Connect on.

## Demo data

Automated checks use Jellyfin's public demo server.

- Address: `demo.jellyfin.org/stable`
- User: `demo`
- Password: empty

The server resets daily at 06:00 ET. Its videos are small MP4 files with one AAC track, no subtitles and no chapters. Matroska, HEVC, Dolby Vision, several audio tracks, embedded subtitles and chapters need a server of your own; sign in to it with `sign-in-server.yaml`.

## Maestro flows

Run sign-in first. The other flows expect a signed-in session. Both sign-in flows sign out first when a session is open.

```sh
maestro --device <udid> test --test-output-dir <dir> apple/maestro/sign-in-demo.yaml
maestro --device <udid> test --test-output-dir <dir> apple/maestro/rotate-home.yaml
```

`sign-in-server.yaml` signs in to any server from environment values. Read the password from a file, and delete the run's folder in `~/.maestro/tests/` and the logs in the output folder afterwards, because Maestro writes environment values to its logs:

```sh
maestro --device <udid> test --test-output-dir <dir> -e NAV_SERVER=<address> -e NAV_USER=<user> \
  -e NAV_PASSWORD="$(cat <password file>)" apple/maestro/sign-in-server.yaml
```

`player-controls.yaml` plays the first hero title, waits for the clock to move, and opens the Audio & subtitles drawer. Maestro taps in portrait coordinates while the player is landscape, so its drawer tap is a point for a 402 x 874 iPhone; see the flow's comments.

`skip-intro.yaml` and `up-next.yaml` open Pioneer One on the demo server with fake segments. The first taps "Skip intro" and checks the clock. The second starts 75 seconds before the end, waits for the Up Next card and plays the next episode. On the iPhone Air simulator with iOS 27.2, Maestro taps in landscape point coordinates while the player is landscape, so these flows tap landscape points (`PILL_X`, `PLAY_X` and their pairs). Change them for other devices.

`takeScreenshot` writes only inside `--test-output-dir`. To record video while a flow runs:

```sh
xcrun simctl io <udid> recordVideo <file>.mp4
```

## Window resize UI test

Maestro swipes cannot grab the window resize grabber, so this check is an XCUITest.

1. On an iPad simulator, open Settings > Multitasking & Gestures and choose Windowed Apps (or Stage Manager).
2. Sign in to the app first.
3. Run:

```sh
xcodebuild -project apple/Navigator.xcodeproj -scheme Navigator \
  -destination 'id=<udid>' test -only-testing:NavigatorUITests/WindowResizeUITests
```

The class has two tests: `testHomeFollowsWindowResize` and `testHeroPageSurvivesWindowResize`.

## Player UI tests

Maestro's swipe misses the timeline while the player is landscape, so scrubbing is an XCUITest. Sign in first, then:

```sh
xcodebuild -project apple/Navigator.xcodeproj -scheme Navigator \
  -destination 'id=<udid>' test -only-testing:NavigatorUITests/PlayerUITests
```

`testClockAdvancesAndScrubSeeks` checks the clock, pauses, drags the timeline from 15% to 60% and holds for four seconds (take simulator screenshots then to see the scrub preview), and checks the seek. `testTracksDrawerOpensAndCloses` opens the drawer and closes it from the backdrop. `testSeekThenCloseReportsProgress` seeks to the middle, closes, goes back to Home and waits for Continue Watching, which the player reloads when it closes. `testPlaysRequestedItem` plays any item by ID through the Debug launch arguments, for titles that are not on Home; pass `TEST_RUNNER_NAV_PLAY_ITEM=<id>` (and optionally `TEST_RUNNER_NAV_PLAY_SOURCE=<source id>`) to xcodebuild. Add `TEST_RUNNER_NAV_SUBTITLE_ROW=<drawer row id>` to pick a subtitle and wait for a cue, with `TEST_RUNNER_NAV_SUBTITLE_KIND=bitmap` for picture subtitles. It also scrubs from 20% to 80% and opens the chapters drawer when the title has chapters, and saves screenshots of playback, the chrome, the drawer, the subtitle, the scrub and the chapters in the result bundle.

## Opening a title in debug builds

Debug builds open a title page from a launch argument, so checks can reach a title that Home does not show:

```sh
xcrun simctl launch <udid> app.navigator.apple.prototype -NavigatorOpenTitle series:<item id>
```

`movie:<item id>` and `episode:<series item id>:<season>:<episode>` work too.

## Fake library in debug builds

Debug builds can replace the library browser's server with a generated library, to check scrolling, letter jumps and paging at a size the demo server does not have:

```sh
xcrun simctl launch <udid> app.navigator.apple.prototype -NavigatorFakeLibrary 10000
```

The number is the title count. The titles, years, watched states and art are generated the same way on every launch, and each page, letter count and image arrives after a short delay, as from a server. The source is `Navigator/Library/LibraryFakeSource.swift`. A fake title opens a placeholder title page. Release builds ignore the argument.

## Accessibility identifiers

Tests and flows find views by these identifiers.

- Sign-in: `sign-in-address`, `sign-in-username`, `sign-in-password`, `sign-in-submit`, `sign-in-error`, `sign-in-close` (drawer and dialog), `sign-in-quick-connect`
- Quick Connect sign-in: `quick-connect-code`, `quick-connect-status`, `quick-connect-back`, `quick-connect-error`, `quick-connect-retry`
- Settings: `settings-authorize-device`; on the Authorize a device page `authorize-code`, `authorize-submit`, `authorize-success`, `authorize-error`
- Home: `home`, `home-hero`, `hero-dots`, `hero-view-<id>`, `hero-play-<id>`, `rail-<id>`, `poster-<id>`, `continue-<id>`
- Tabs: `tab-home`, `tab-library`, `tab-downloads`, `tab-search` (on Apple TV also `tab-settings`). `account-button` opens Settings from the Home, Library and Downloads roots.
- Library: `library`, `library-grid`, `library-views` (the library picker), `library-view-<library id>`, `library-count`, `library-item-<item id>`, `library-letter-index` (one adjustable element), `library-view-options`, `library-open-filters`, `library-clear-filters`, `library-loading`, `library-message`, `library-retry`, `library-empty-clear-filters`, `library-sign-in`
- Library filters: `library-filters`, `library-filter-watch`, `library-filter-favorites`, `library-filter-genre-<genre>`, `library-filter-decade-<year>`, `library-filter-rating-<rating>`, `library-filters-clear`, `library-filters-done`, `library-filters-retry`
- Title: `title-<id>`, `title-scroll`, `title-content`, `title-name`, `title-compact-name`, `title-back`, `title-facts`, `title-actions`, `title-play`, `title-shuffle`, `title-like`, `title-overview`, `title-credits`, `title-cast`, `title-recommendations`, `title-networks`
- Episodes: `season-heading`, `season-picker` (tap its items by season name), `episode-carousel`, `episode-card-<season>-<episode>`
- Streams: `stream-selector`, `stream-selector-close`, `stream-selector-title`, `stream-results`, `stream-overview`, `stream-refresh`, `stream-quality-filter`, `stream-filter-<option>`, `stream-show-results`, `stream-clear-filters`, `stream-card-<media source id>`; on iPad also `stream-ipad-backdrop`, `stream-tablet-identity`, `stream-tablet-results`
- Player: `player`, `player-video`, `player-close`, `player-loading`, `player-first-frame`, `player-progressed`, `player-play-pause`, `player-back-10`, `player-forward-10`, `player-seek-feedback`, `player-speed-boost`, `player-buffering`, `player-pip`, `player-metadata`, `player-title`, `player-chapters`, `player-fit`, `player-speed`, `player-tracks`, `player-timeline`, `player-scrub-preview`, `player-scrub-thumbnail`, `player-elapsed`, `player-remaining`, `player-subtitle`, `player-subtitle-bitmap`, `player-chrome-visible`, `player-error`, `player-retry`
- Player drawer: `player-drawer-tracks`, `player-drawer-chapters`, `player-drawer-dismiss`, `playback-audio-select-first`, `playback-audio-select-<n>`, `playback-audio-active`, `playback-subtitle-off`, `playback-subtitle-select-first`, `playback-subtitle-select-<n>`, `playback-subtitle-active`, `player-chapter-<n>`, `player-chapter-active`

`player-first-frame` appears once the first frame shows. `player-progressed` appears once the clock has moved a second past that point. `player-chrome-visible` exists while the controls show; hidden controls stay in the accessibility tree, so tests read this marker instead. The three markers are hidden from VoiceOver.

## Known gaps

- The demo server's MP4 files have no subtitles, chapters or extra tracks, so those were checked on a server of your own (see Demo data), not in automated runs.
- On the simulator, AetherEngine decodes video in software, so 4K playback there is slower than on a device. Hardware decoding is unverified on a device.
- Subtitles do not show in Picture in Picture.
- The player text uses the system font, and the icons go through local shims, until the shared `.navigatorFont` roles and `LucideIcon` land; `PlayerFont` and `PlayerIcon` are the switch points.
- tvOS builds and has focus styles, Play/Pause and Menu handling, but is unverified on a simulator. Software Picture in Picture does not show on tvOS.
- The version picker for titles with several media sources belongs to the title page; the player only takes a source ID.
