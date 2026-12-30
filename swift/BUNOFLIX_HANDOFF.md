# BunoFlix: full context for continuing work

Last updated 31 Dec 2026. Read all of this before changing anything.

---

## 1. Who and what

- **Owner:** Coriolis (GitHub `Coriol1s`). Not a professional developer; works in textiles/fashion and owns a clinic. Uses a Windows PC and an iPad Pro, and has an iPhone. **No Mac.** All iOS builds run on GitHub-hosted macOS runners.
- **App:** BunoFlix, a personal Jellyfin client.
  - Installed by sideloading (free Apple ID) through an AltStore/SideStore source, on iPhone, and inside **LiveContainer** on the iPad.
  - Apple Intelligence / Foundation Models works inside LiveContainer (the owner confirmed this).
- **Home server:** Ubuntu.
  - Jellyfin, Seerr (Jellyseerr/Overseerr), Radarr, Sonarr, Tailscale (VPN plus Funnel public addresses) and Uptime Kuma.
  - Each service has a Tailscale VPN address and a Funnel address; the app should use whichever answers.
  - Server terminal commands must be single lines (chain with `&&`, write files with `printf`, never nano or multi-line paste).
- **Moonbase:** Moonfin's Jellyfin server plugin (`github.com/Moonfin-Client/Plugin`). Its settings sync, Seerr proxy, TMDB/MDBList, rows and watch parties must keep working with BunoFlix.

## 2. Working rules the owner has set

1. Plan, show the plan or mockups, and get approval for big UI changes. When the owner says "build it", build everything in one go.
2. GitHub access is granted: push to `main` and start builds freely.
3. **Don't keep polling CI builds.** Start them; the owner says when one is done. (One check right after it should have finished is fine.)
4. Optimise for speed and snappiness everywhere, without losing any functionality.
5. Keep every existing feature unless told otherwise. Redesigns change the look, not the options.
6. "revert to 3.1.32" means restore the Flutter app from branch `backup/3.1.32` (commit 848cf33): point `main` back at it and fix `altstore/source.json`.
7. Explain limits plainly; don't overclaim.

## 3. Repo layout: `github.com/Coriol1s/BunoFlix`

| Path | What |
|---|---|
| `lib/`, `ios/`, `packages/`, `pubspec.yaml` | **Flutter BunoFlix** (fork of Moonfin-Core), the app in daily use |
| `swift/` | **Swift BunoFlix**, the native rewrite in progress, based on Navigator's `apple/` app (GPL-3.0, `LICENSE` copied) |
| `altstore/source.json`, `altstore/update_source.py` | SideStore/AltStore source. `update_source.py VERSION IPA URL [size] [bundleId]`; a non-`org.moonfin.app` bundle creates/updates the "BunoFlix Swift" entry |
| `.github/workflows/bunoflix-ios.yml` | Flutter iOS build → release `v3.1.<run>` → source |
| `.github/workflows/bunoflix-swift-ios.yml` | Swift iOS build (inputs: `runner`, `publish`) → release `swift-v1.0.<run>` → source |
| `assets/images/ask_buno.png` (+2.0x, 3.0x) | Ask Buno icon: the owner's pug line drawing, white lines on transparent |
| `assets/branding/icon-1024.png` | BunoFlix icon |
| `mood-art/<mood>.jpg` | Art for the mood tiles |
| Branch `backup/3.1.32` | Pre-Navigator Flutter version (revert point) |

**Build commands**
```
gh workflow run bunoflix-ios.yml --repo Coriol1s/BunoFlix --ref main -f runner=macos-15
gh workflow run bunoflix-swift-ios.yml --repo Coriol1s/BunoFlix --ref main -f runner=macos-15 -f publish=false   # true to publish
```
`macos-15` has **Xcode 26.3**. Moonfin's AetherEngine fork compiles there; `macos-latest` (Xcode 26.6) does not. Don't run two builds of the same app at once; cancel the older one.

**App IDs:** Flutter `org.moonfin.app`; Swift `com.coriolis.bunoflix.swift`. Both are listed in the one source.

---

## 4. Flutter BunoFlix: current state

### 4.1 Built so far (newest build succeeded, commit 5941c26)
- **Navigator look:**
  - Settings › Appearance › Navigator style: on by default, blue accent with an accent picker, Ask Buno switch.
  - Sunghyun Sans font, hero carousel, rails, title page.
  - Files: `lib/navigator/nav_prefs.dart`, `nav_ui.dart`, `nav_home.dart`, `nav_detail_bits.dart`, `nav_aurora.dart`, `nav_launch.dart`, `lib/ui/screens/detail/navigator/navigator_detail_content.dart`, `packages/design/.../navigator_theme_spec.dart`.
- **Liquid-glass material:** `lib/navigator/nav_glass.dart`.
  - `NavGlass`: blur, saturation boost, white tint, light-catching rim.
  - `NavGlassButton`: spring press.
  - `NavRouteBlur` in `nav_ui.dart` fades the blur with its pop-up, which fixed the "aftershadow" left after menus closed.
- **Tab bar:** glass capsule with Ask Buno as a glass circle beside it (`lib/navigator/nav_tab_bar.dart`). Same tabs as before.
- **Player** (`lib/ui/screens/playback/video_player_screen.dart`, `_buildNavChrome` and helpers), modelled on Navigator's demo:
  - ✕ top left; watch party, PiP, AirPlay/cast, rotation lock and OSD lock top right.
  - Three glass circles in the middle (back 10, play/pause, forward 10).
  - Bottom left: "S6 E1 · Episode" over the film's own title logo (the owner wants the logo, not plain text).
  - Bottom right: glass buttons for next episode, subtitles (solid white when on), audio, speed, quality, and "…" for everything else. Previous episode lives in "…".
  - Timeline: thin bar with chapter gaps, elapsed on the left, "-remaining" on the right. Dragging thickens it, fades the other controls and shows a large trickplay preview.
  - Buttons are 54 pt on iPad and 46 pt on iPhone. The track/quality pop-ups are glass.
  - Bitrate list: Auto (up to X Mbps), 200, 120, 80, 60, 40, 20, 10, 5, 2, 1.
- **Skip intro/outro:** glass capsule "» Skip intro / » Skip outro" above the bottom-right buttons, with a shrinking fill as countdown. Tap skips; long-press dismisses. (`lib/ui/widgets/playback/skip_segment_overlay.dart`, `_navPill`.)
- **Seek:** 10 s both ways. Settings › Video playback changes it. A one-time switch per account (`NavPrefs.applyOnce`) also runs where settings aren't per-profile.
- **Continue Watching** plays straight away:
  - a black loading screen (`playOnly` route), never the title page; Back returns Home
  - long-press still offers "Go to title"
  - a one-time switch per account (`NavPrefs.applyPlayOnSelectOnce`) sets the setting to Play.
- **Poster → title page zoom** with pull-down to close and left-edge swipe (`lib/navigator/nav_zoom.dart`).
- **Watch party in the player** (`lib/navigator/nav_party.dart`):
  - Uses Jellyfin **SyncPlay**: start, join open parties, copy invite (`moonfin://party?code=<groupId>`, route `/watch-party`), members, "wait for everyone", leave.
  - **No chat**, because SyncPlay has none. The owner wants Moonbase watch parties, which have chat (see §6.5).
- **SubDL** (`lib/personal/buno_subdl.dart`):
  - Key is in Settings › Integrations › BunoFlix recommendations (the owner has it set).
  - Search tries the TMDB id, then IMDb, then name; retries without the language filter; downloads anonymously if the key is refused.
  - Errors are shown, and there's a "Test SubDL" button.
- **Ask Buno** (`lib/navigator/nav_ask.dart` + `ios/Runner/BunoAskChannel.swift`, method channel `bunoflix/ask`):
  - Apple Foundation Models on device (iOS 26). Swift methods: `availability`, `prewarm`, `route`, `pick`, `pickScene`, `planScene`, `rateChunk`, `answer` (streams `askPartial`), `listenStart`/`listenStop` (SFSpeechRecognizer, sends `askHeard`).
  - UI: small glass card above a glass composer over the page, "Thinking" dot grid, stop button.
  - Commands: play, resume, next episode, open, request (Seerr), recommend from home rows, questions about the title on screen.
- **Scene finding** (`lib/navigator/nav_scene.dart`):
  - **Dialogue source**, in order: the file's text subtitles; SubDL English (matched to the release, not added to the library); the Jellyfin subtitle plugin (added to the library); no subtitles at all means plot position only.
  - **Placing the scene:** Wikipedia plot → the model picks the plot sentence (`planScene`) → `alignPlot` (DP aligning plot sentences to 60 s dialogue bins in order) → search that span (keywords, likely lines, sound captions) → the model picks the minute, then the line (`pickScene`).
  - **Sound captions** like "[thunder]" are merged in from a hearing-impaired SubDL subtitle, with times matched via shared lines (`_withSounds`, handles PAL 25/23.976 speed).
  - **Fallback:** full-script chunk reading (`rateChunk`) only when there's no plot.

### 4.2 Owner's latest verdict (21 Dec, 23:30)
- **Ask Buno is "still not built or working accurately."** It needs real work: make commands and scene finding dependable, and match Navigator's Ask Navigator look and feel.
  - Scene test case: "play the scene from Shutter Island where the storm comes". Before the plot-alignment rewrite it returned wrong late-film times (1:15 to 1:50); the storm is around 40 to 50 minutes in.
  - The on-device Apple model is small (about 3B) and weak on film knowledge, which limits accuracy.
- **Open decision, ask the owner:** add an optional cloud model (Claude/Gemini API key in settings) for scene finding and harder questions. It would read the whole subtitle file plus the plot and is far more accurate, but it sends text off the device and costs a little per search. The owner has not chosen yet.
- The player and skip pills were rebuilt to match the Navigator demo; the owner has not yet re-judged them.

### 4.3 Owner's design expectations (apply to both apps)
- "Very Apple-like", matching Navigator's demo video:
  - Liquid Glass everywhere, glass circles over video, buttons that aren't tiny, smooth springy motion.
  - Ask is a **small glass window** that blends in, not a full-screen overlay.
- Keep every player button and feature; only the look changes. Keep the stylised title logo.
- Bottom tab bar: same options, new glass look, Ask Buno floating beside it.
- Watch party built into the player.

### 4.4 Flutter dev notes
- Local check: `flutter analyze lib packages/design` (Flutter 3.47.9). Remaining warnings are pre-existing.
- Swift in `ios/Runner` is only compiled by CI.
- `lib/ui/screens/playback/video_player_screen.dart` is about 9,000 lines; search before editing.
- BunoFlix-only features: `lib/personal/` (ranker, taste, config, config sync, net failover, SubDL, arr, Sonarr episodes, Trakt calendar, watch order, auto sign-in, health, settings screen).

---

## 5. Swift BunoFlix (`swift/`): current state

### 5.1 Base
- Copy of Navigator's `apple/` app: SwiftUI, iOS/tvOS 18+, Swift 6 language mode (strict concurrency).
- Packages:
  - `Packages/NavigatorKit`: jellyfin-sdk-swift 3.4.0, Home, TMDB, Cinemeta, MDBList, Seerr, Ask tools, downloads.
  - `Packages/NavigatorPlayer`: AetherEngine 7.79.1 + AVPlayer engines.
- **Rebranded:**
  - display name BunoFlix, BunoFlix AppIcon (classic asset; Navigator's Icon Composer `.icon` reference removed)
  - mic/speech usage strings; URL schemes `moonfin` and `bunoflix`
  - iOS 27-only `.prominent` tab role wrapped in `#if compiler(>=6.4)`.
- **Base build SUCCEEDED** on `macos-15` / Xcode 26.3 (run 50857217114, commit 94d55a7, `publish=false`). Upstream AetherEngine 7.79.1 compiles on Xcode 26.3.
- The Xcode project uses **synchronized folders**: any new `.swift` file under `swift/Navigator/` is compiled automatically. No pbxproj edits needed.
- Key Navigator files:
  - `Navigator/NavigatorApp.swift` (app entry, environment objects), `HomeView.swift`
  - `Shell/MainTabView.swift`, `Screens/SettingsView.swift`
  - `Player/PlayerModel.swift` (`togglePlay`, `seek(to:)`, engine), `Player/PlayerScreen.swift`, `Player/PlayerChrome.swift`
  - `Ask/*` (Ask Navigator UI), `Requests/*` (Seerr)
  - `Packages/NavigatorKit/Sources/NavigatorKit/{AppModel,HomeStore,TMDB,MetadataClient,AskNavigator,AskNavigatorTools,JellyfinService*}.swift`.
- Navigator's catalog is keyed by **IMDb IDs** (`CatalogTitle.id` = `tt…`; `CatalogEntry.libraryItemID` = Jellyfin item id; `JellyfinLibraryIndex.entry(title)` maps IMDb → library item). TMDB-only titles must be resolved to IMDb.

### 5.2 Added after the successful build (commit 13cd28b; NOT compiled yet; expect errors)
- **NavigatorKit hooks:**
  - `HomeStore.extraSections: (@MainActor @Sendable (JellyfinService, JellyfinLibraryIndex?) async -> [CatalogSection])?`
  - `HomeStore.refreshExtraSections()`.
  - BunoFlix rows have ids starting `buno:`. They load after the library rows publish, and the old copy stays visible until the new one arrives.
  - `TMDBClient.bunoTitle(detail: Data, kind:) -> CatalogTitle?` from a TMDB detail fetched with `append_to_response=external_ids,images`.
- **`swift/Navigator/Buno/BunoCore.swift`:**
  - `BunoHTTP`: `send`, `request`, `all` (parallel, width 10), `url`.
  - `BunoJSON` helpers; `JSONObject` = `[String: Any]` with `[obj:]`, `[arr:]`, `str`, `num`, `int`.
  - `BunoKeychain`: keychain plus a UserDefaults copy, because LiveContainer's keychain can be empty.
  - `BunoJellyfin`: REST with the session token, `displayPreferences`, `customPref`, `saveCustomPref`, `playedTMDB`.
  - `AppModel.buno`.
- **`BunoConfig.swift`** (`@MainActor @Observable`, `.shared`):
  - All BunoFlix settings, using exactly the Flutter `toSyncJson` keys.
  - `pull()`/`push()` against Jellyfin DisplayPreferences id `bunoflix-config`, client `bunoflix`, CustomPrefs key `config`; newest `stamp` wins.
  - **So the Swift app inherits the owner's TMDB/SubDL/Trakt/Simkl/Seerr/Arr keys, tokens and tuning automatically.**
  - Trakt device-code and Simkl device-flow sign-in and refresh; `traktHeaders`, `simklHeaders`.
- **`BunoTaste.swift`:** taste log plus logistic model. Synced at DisplayPreferences `bunoflix-taste`, key `taste`, in the same JSON shape as Flutter, so both apps share one taste.
- **`BunoRanker.swift`:**
  - Full port of `lib/personal/buno_ranker.dart`: trending, mood picks (18 moods), top 10, similar (seed mix, boosted languages, creators/themes, agree threshold), because-you-watched ×3, new in boosted language, anime airing/new/for-you, hidden gems, Trakt watchlist.
  - History from Trakt (watched, ratings 9+ loved / ≤4 avoid, dropped), Simkl anime (with TMDB matching cache) and Jellyfin played; seeding the model from history; ML server `POST {mlUrl}/score`.
  - `buildRows() -> [Row(id, title, items: [BunoCand])]`. TMDB key works as v3 `api_key` or v4 bearer.
- **Naming conflict:** a fileprivate `String.trimmed` exists in `Navigator/Ask/AskNavigatorActions.swift`, so Buno code uses `.bunoTrim`.

### 5.3 Swift to-do, in order
1. **Wire the rows to Home** (`Buno/BunoRows.swift`):
   - In `NavigatorApp.init`, set ClientInfo name "BunoFlix".
   - Set `HomeStore.extraSections` to a closure that:
     - sets `jellyfin` on BunoConfig, BunoTaste and BunoRanker from `service.session`
     - `await BunoConfig.shared.pull()` and `BunoTaste.shared.pull()`
     - `buildRows()`
     - resolves every BunoCand to a CatalogTitle (TMDB detail `?append_to_response=external_ids,images&include_image_language=en,null`, then `TMDBClient.bunoTitle`), with a disk cache of tmdb → CatalogTitle (Codable, about 2,000 entries)
     - maps through `index?.entry(title)`
     - returns `CatalogSection(id: "buno:<rowId>", name:, items:)`.
2. **Mood chips** above `buno:mood` in `HomeView.catalogs`. Tap sets `BunoRanker.shared.mood`, then `model.homeStore.refreshExtraSections()`.
3. **Taste signals:**
   - `BunoTaste.recordOpen("movie|tv:<tmdbID>")` when a title page opens.
   - "Not interested" context action → `recordDismiss`.
   - "Add to Trakt watchlist" action.
4. **BunoFlix settings section** in `SettingsView`:
   - keys, Trakt/Simkl sign-in (show the code and URL, poll), ML URL/token
   - row toggles and levers (same as Flutter), sync status, "Test SubDL", Similar-row report (`BunoRanker.lastReport`)
   - Seerr/Radarr/Sonarr addresses (VPN + Funnel) and keys.
5. **Moonbase** (API in §6). Detect with `GET /Moonfin/Ping`.
   - Watch parties with chat and reactions: create, join by code, list rooms, members, host controls.
   - Synced play/pause/seek through `PlayerModel` (`togglePlay`/`seek` send `transport_request` when in a party; apply incoming `transport_command` at `execute_at` using the `Time` offset; send `state_report` with `is_ready` for the start handshake).
   - Party button in the player, glass chat panel, deep link `moonfin://party?code=`.
6. **Ask Buno:**
   - Rename Ask Navigator → Ask Buno; pug icon from `assets/images/ask_buno.png`.
   - Keep Navigator's Ask UI (the owner likes it).
   - Port the commands and scene finding from Flutter (`nav_ask.dart`, `nav_scene.dart`, and the FoundationModels prompts in `ios/Runner/BunoAskChannel.swift`) into `AskNavigatorTools.swift` / `Navigator/Ask/`.
   - Ask the owner about the optional cloud model (§4.2).
7. **SubDL** in the player's subtitle drawer:
   - search
   - download the zip, take the subtitle out
   - upload with `POST /Videos/{id}/Subtitles` `{Language, Format, IsForced:false, Data: base64}`
   - reload tracks.
8. **Networking and sign-in:**
   - Server failover between `jellyfinVpn` and `jellyfinFunnel` (probe `/System/Info/Public`, first that answers; recheck on network change).
   - Automatic sign-in.
   - Direct Seerr with the API key (pre-fill Navigator's Seerr connect from BunoConfig).
   - Radarr/Sonarr tools, Trakt calendar, watch order, health screen (Flutter `lib/personal/`).
9. **Build → fix → publish:**
   - Expect Swift 6 concurrency errors. Keep Buno types `@MainActor`; only `Data`/`URLRequest`/value types cross into task groups; mark closures `@Sendable` where stored.
   - Once green, `publish=true`.

---

## 6. Moonbase API reference (from `Moonfin-Client/Plugin`)

### 6.1 Auth and base
- Jellyfin serves Moonbase at the server root.
- Send the normal Jellyfin token: `Authorization: MediaBrowser Token="…"` or `X-Emby-Token`.
- `GET /Moonfin/Ping` answers without auth: `{installed, version, settingsSyncEnabled, jellyseerrEnabled, …}`.

### 6.2 Endpoints the Flutter app uses (prefix `/Moonfin/`)
- **Settings:** `Settings`, `Settings/Profile`, `Settings/Resolved`, `Settings/Stream`; `Pin`, `Pin/Verify`; `AccessWindow`.
- **Seerr proxy:** `Seerr/Config`, `Seerr/Api/...`.
- **TMDB:** `Details`, `Reviews`, `EpisodeRating`, `SeasonRatings`, `StudioLogos`, `StudioImage`, `ProductionCompanies`, `PersonLinks`, `NextEpisode`, `Thumb`.
- **MDBList:** `Ratings`, `WatchingNow`.
- **Rows and badges:** `CustomRows/Items`, `Seasonal/Row`, `Collections`, `PosterBadges/Items`, `AnimeMarkers/Series|Items`, `SmartSearch`.
- **Other:** `Bookmarks`, `Calendar/Reminders`, `Notifications/Register|Prefs|Test`, `Themes`, `Messages`, `UserRatings/Mine`, `Transcodes/Mine`, `LiveTv/...`, `Games/Libraries`, `MiniGames`, `Web` (hosted web app).

### 6.3 Watch parties: `/Moonfin/WatchParty/...`
Room calls also send `X-Moonfin-Room-Token: <token>`.
- `GET Config`; `GET Time` → `{server_time}` (for the clock offset).
- `GET Rooms` → `{rooms:[{room_id, host_name, member_count, members_preview[], phase, playback_state, position_seconds, selected_content_id, content_title, content_type, series_name, season, episode, has_pin, guest_control_policy, is_member, created_at}]}`.
- `POST Rooms {content_id?, pin? (4–8 digits), guest_control_policy: host_only|guests_can_pause|everyone, room_id? (UUID)}` → `{room: RoomDto, token}`. `content_id` is the Jellyfin item id.
- `POST Join {code | room_id, pin?}` → `{room, token}`. Errors: `pin_required`, `wrong_pin`, `full`, `no_access`, `not_found`, `too_many_attempts`.
- `GET Rooms/{id}/events?cursor=N&wait=25` is a long poll → `{cursor, reset?, messages:[…]}`. Message `type`s:
  - `snapshot{room}`
  - `chat_history{messages[]}`
  - `chat{id, member_id, display_name, text, sent_at}`
  - `reaction{member_id, display_name, reaction}`
  - `transport_command{command:{command_id, generation, action: play|pause|seek, position_seconds, execute_at, playback_state, by_display_name, countdown}}`
  - `notice`, `removed{reason}`, `room_closed`, `error`, `suggestions_update`.
- `POST Rooms/{id}/messages {messages:[…]}` (at most 20), each one of:
  - `{type:"chat", text}`
  - `{type:"reaction", reaction: love|haha|wow|sad|fire|popcorn}`
  - `{type:"transport_request", action, position_seconds}`
  - `{type:"state_report", session_id, position_seconds, is_paused, is_ready, command_id, status: joining|ready|in_sync|catching_up|buffering|not_watching}`
  - `{type:"buffering", position_seconds}`
  - `{type:"attach_session", session_id}`
  - `{type:"ping", client_sent_at}` → `pong`.
- **Host:** `POST Rooms/{id}/stage {content_id}`, `start {position_seconds}` (enters a "waiting" state until everyone reports ready, then a play command), `stop`, `close`, `policy {guest_control_policy}`, `pin {pin}`, `promote {member_id}`, `remove {member_id}`, `voting {voting}`.
- **Anyone:** `leave`; suggestions `GET/POST Rooms/{id}/suggestions`, `POST Rooms/{id}/Suggestions/{sid}/Vote`, `DELETE Rooms/{id}/Suggestions/{sid}`.
- **RoomDto:** `room_id, code, invite_path, invite_url, phase (lobby|playing), playback_state (waiting|playing|paused), selected_content_id, guest_control_policy, is_paused, anchor_position_seconds, anchor_at, generation, self_role, self_can_control_transport, self_member_id, members[{profile_id, display_name, is_host, is_self, connected, user_id, status, avatar_url}], has_pin, content_title, content_type, series_name, season, episode, chat_enabled, reactions_enabled, max_members, created_at`.
- **Links:** invite page `GET /Moonfin/Party/{code}` (no sign-in); Moonfin's deep link `moonfin://party?code=…&server=…&address=…`.

---

## 7. Other settings stored on the Jellyfin profile
- `bunoflix-config` / `config`: BunoFlix settings JSON (`stamp` = ms epoch, newest wins).
- `bunoflix-taste` / `taste`: taste log JSON `{v, opened, dismissed, shown, ipos, ineg, w, wn, feats, learned}`.
- Both use DisplayPreferences client `bunoflix`.

## 8. Design references
- Navigator repo: `github.com/AyaanZaveri/navigator` (Swift app in `apple/`; `DESIGN.md` has tokens).
- The owner's Navigator demo video showed:
  - **Player:** glass circles, ✕ top left, episode line plus title bottom left, glass buttons bottom right with subtitles solid white when on, thin chapter timeline with times either side, big scrub preview.
  - **Skip:** glass "» Skip intro" pill.
  - **Ask:** small glass card above a glass composer just above the keyboard; send button turns into a stop button; "Thinking" with a dot grid; answer card with poster, "TV show · Drama · Mystery", chips (year, seasons, IMDb rating, age rating), then a one-line answer.
- Design mockup canvas (claude.ai artifact): slug `492fbd99-c9d9-43e3-be0d-49498343a331`.

---

## 9. Prompt to start the new session

> I'm continuing work on BunoFlix, my personal Jellyfin client. The repo is Coriol1s/BunoFlix and you have push access.
> First read `swift/BUNOFLIX_HANDOFF.md` in full. It has the complete context, my rules, file maps, the Moonbase API and the to-do lists.
>
> Current status:
> - The Swift base build succeeded on macos-15 / Xcode 26.3 (run 50857217114).
> - The BunoFlix code added after it (commit 13cd28b) has not been built yet.
> - In the Flutter app, Ask Buno still isn't working accurately (commands and scene finding).
>
> What I want:
> 1. Finish the Swift BunoFlix by working through §5.3 in order, then build with `bunoflix-swift-ios.yml` (runner macos-15). Fix compile errors until it builds, then publish it to my AltStore source.
> 2. Keep everything BunoFlix has: recommendation rows and moods, Moonbase (including watch parties with chat in the player), Ask Buno with dependable commands and scene finding, SubDL, Trakt/Simkl, Seerr/Radarr/Sonarr, VPN/Funnel failover and auto sign-in.
> 3. Make it look and feel as close to Navigator and Apple as possible (Liquid Glass, Navigator's player and Ask), and optimise for speed.
> 4. Before building Ask Buno, ask me whether to add an optional cloud model for better scene finding.
>
> Rules:
> - Build everything in one go once I approve.
> - Give server commands as single lines.
> - Start CI builds but don't keep checking them; I'll tell you when one is done.
> - Ask before anything irreversible.
> - "revert to 3.1.32" restores the Flutter app from the `backup/3.1.32` branch.

---

## Nuvio mode (Swift app, 31 Dec 2026)

- **Two apps in one.** `Navigator/Nuvio/AppMode.swift` holds the choice, the launch chooser and the tiles at the top of Settings. `AppModel.nuvioMode` swaps Home's store; `AppRouter` keeps each mode's tabs and sends titles that aren't Jellyfin's (`NuvioCatalog.isLibraryID`) to catalog pages.
- **`Packages/NuvioKit`** (no UI, builds and tests on Linux): Stremio addons, stream ranking, plugins (QuickJS), the Nuvio account and sync (`NuvioStore`, `NuvioCloud`), the on-device ranking model (`TasteModel`, same maths as the old ML server) and the GitHub taste client (`TasteRepository`).
- **Playing:** `PlaybackRequest.nuvio` makes `PlayerModel` open an addon's source. Progress goes to `NuvioStore`, and to Trakt through `TraktScrobbler`. Library plays never go to Trakt from the app.
- **Taste:** `BunoTaste` syncs to `taste.json` in the private repository from Settings, and to the Jellyfin profile when the server answers. The ML server is no longer used; its two settings stay in the synced JSON for the Flutter app only.
- **Rules kept:** the taste repository gets the taste log only; the app refuses a public one. Plugins never see saved sign-ins, the TMDB key or private network addresses. Nuvio profiles are never deleted. Torrent results are counted and hidden.
- **Going back:** branch `backup/swift-1.0.29` is the version before this.
