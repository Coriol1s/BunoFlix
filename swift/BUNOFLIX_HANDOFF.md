# BunoFlix: handoff notes (21 Dec 2026)

Everything needed to pick this work up in a new session, with Claude or anyone else.

## The two apps

| | Flutter BunoFlix (current app) | Swift BunoFlix (new, in progress) |
|---|---|---|
| Where | repo `Coriol1s/BunoFlix`, root (`lib/`, `ios/`, `packages/`) | same repo, `swift/` folder |
| Based on | Moonfin-Core (Flutter), GPL | Navigator's native Apple app (`github.com/AyaanZaveri/navigator`, folder `apple/`), GPL-3.0 |
| Bundle ID | `org.moonfin.app` | `com.coriolis.bunoflix.swift` |
| Build workflow | `.github/workflows/bunoflix-ios.yml` | `.github/workflows/bunoflix-swift-ios.yml` |
| Version scheme | `3.1.<run number>` | `1.0.<run number>`, release tag `swift-v…` |
| Install | AltStore/SideStore source `altstore/source.json` (raw GitHub URL) | same source, listed as a second app "BunoFlix Swift" |

Start a build: `gh workflow run bunoflix-ios.yml --repo Coriol1s/BunoFlix --ref main -f runner=macos-15`
Swift build: `gh workflow run bunoflix-swift-ios.yml --repo Coriol1s/BunoFlix --ref main -f runner=macos-15 -f publish=false` (set `publish=true` once it compiles).
Preference: start CI builds, don't keep polling them; the user says when a build is done.
Revert the Flutter app to the pre-Navigator version: branch `backup/3.1.32` (commit 848cf33). Reset `main` to it and fix `altstore/source.json`.

## Flutter BunoFlix: state at handoff

Built and pushed (the last builds succeeded):
- Navigator-style look (blue accent; accent colour and style switch under Settings › Appearance › Navigator style).
- Liquid-glass player (`lib/ui/screens/playback/video_player_screen.dart`, `_buildNavChrome`):
  - ✕ top left; party, PiP, AirPlay, rotation and lock top right.
  - Three glass circles in the middle; episode line and title logo bottom left.
  - Glass buttons bottom right (subtitles button white when on), "…" menu for the rest.
  - Chapter-gap timeline with a big scrub preview.
- Glass skip pill ("» Skip intro / outro"), in `lib/ui/widgets/playback/skip_segment_overlay.dart`, `_navPill`.
- Shared glass widgets: `lib/navigator/nav_glass.dart` (NavGlass, NavGlassButton), `nav_ui.dart` (NavRouteBlur fades blur with pop-ups).
- Ask Buno (`lib/navigator/nav_ask.dart`, Swift side in `ios/Runner/BunoAskChannel.swift`):
  - On-device Apple Foundation Models; small glass card above a glass composer; mic dictation.
  - Commands: play, resume, next episode, open, questions about the title on screen.
- Scene finding (`lib/navigator/nav_scene.dart`):
  1. Gets dialogue from the file's text subtitles, else SubDL (English, matched to the release, nothing added to the library), else the Jellyfin subtitle plugin (adds it to the library). With no subtitles anywhere, falls back to plot position only.
  2. Takes the Wikipedia plot, has the model pick the sentence, and lines the plot up with the dialogue in order (`alignPlot`, a DP over 60-second bins).
  3. Searches the span around it; the model picks the minute, then the line.
  4. Merges hearing-impaired sound captions, with timing matched via shared lines (`_withSounds`).
  5. Full-script chunk reading only when there's no plot.
- SubDL (`lib/personal/buno_subdl.dart`): searches by TMDB, then IMDb, then name; retries without the language filter; downloads anonymously if the key is refused; shows errors; "Test SubDL" button in BunoFlix settings.
- Watch party in the player (Jellyfin SyncPlay, `lib/navigator/nav_party.dart`):
  - Start, join, copy invite (`moonfin://party?code=<groupId>`, route `/watch-party`), members, leave. No chat.
- Continue Watching plays directly via a `playOnly` route (black loading page). One-time switch per account: `NavPrefs.applyPlayOnSelectOnce`.
- Seek 10s both ways: one-time switch per account in `NavPrefs.applyOnce`. Settings › Video playback changes it.
- Bitrate list matches Settings; zoom from poster into title page with pull-down / edge-swipe to close (`lib/navigator/nav_zoom.dart`).

Known open issues / user complaints still to verify on device:
- Was the player still too small or not Apple-like enough? Not re-checked since the last rebuild.
- Was scene finding ("where the storm comes" in Shutter Island) accurate after the plot-alignment rewrite? Not yet tested.
- The grey circle top centre in screen recordings is iPad AssistiveTouch, not the app.

## Swift BunoFlix: state at handoff (about 25% done; NOT yet compiled)

Done:
- `swift/` = Navigator `apple/` copy, rebranded:
  - display name BunoFlix, BunoFlix AppIcon (classic asset; Icon Composer `.icon` removed)
  - mic/speech strings, `moonfin://` and `bunoflix://` URL schemes
  - the iOS 27-only `.prominent` tab role wrapped in `#if compiler(>=6.4)`
- Navigator's own CI used Xcode 27.2 on self-hosted runners. Ours tries `macos-15` (Xcode 26.x). The first run (id 50857217114) was still queued at handoff. If it fails on Xcode/AetherEngine version, try `-f runner=macos-26`, or pin the AetherEngine fork Moonfin uses: `RadicalMuffinMan/AetherEngine` @ `22179bb90bb688c704a1a4c72c2eadb893779785` (compiles on Xcode 26.3). Navigator pins `superuser404notfound/AetherEngine` 7.79.1.
- NavigatorKit hooks:
  - `HomeStore.extraSections` (rows with ids `buno:…`, loaded after library rows) and `refreshExtraSections()`
  - `TMDBClient.bunoTitle(detail:kind:)` builds a CatalogTitle from a TMDB detail with `append_to_response=external_ids,images`
  - Navigator is keyed by IMDb IDs, so every TMDB result must be resolved to IMDb.
- New files in `swift/Navigator/Buno/` (Xcode project uses synchronized folders, so new files are auto-included):
  - `BunoCore.swift`: BunoHTTP (parallel `all`), BunoJSON helpers, BunoKeychain (with UserDefaults copy for LiveContainer), BunoJellyfin (REST with session token, DisplayPreferences read/save, played-history), `AppModel.buno`.
  - `BunoConfig.swift`:
    - All BunoFlix settings, same keys as Flutter `BunoConfig.toSyncJson`.
    - Pull/push to Jellyfin DisplayPreferences id `bunoflix-config`, client `bunoflix`, CustomPrefs key `config`, newest `stamp` wins. So the Swift app inherits the Flutter app's keys, tokens and tuning.
    - Trakt device-code and Simkl device-flow sign-in and refresh.
  - `BunoTaste.swift`: taste log and logistic model, synced at DisplayPreferences `bunoflix-taste` / key `taste` (same as Flutter).
  - `BunoRanker.swift`:
    - Full port of `lib/personal/buno_ranker.dart`: trending, mood picks, top 10, similar, because-you-watched, new in Hindi, anime airing/new/for-you, gems, Trakt watchlist.
    - History from Trakt (watched, ratings, dropped), Simkl anime, Jellyfin played; ML server `/score`.
    - `buildRows()` returns `[Row(id,title,items:[BunoCand])]`.
  - Note: there's a fileprivate `String.trimmed` in `Navigator/Ask/AskNavigatorActions.swift`, so Buno code uses `bunoTrim`.

Still to do in the Swift app, in order:
1. Wire-up, a `BunoRows.swift` that:
   - In `NavigatorApp.init`, sets `HomeStore.extraSections` to a closure that:
     - sets `BunoConfig/BunoTaste/BunoRanker.jellyfin = BunoJellyfin(session: service.session)`
     - awaits `BunoConfig.shared.pull()` and `BunoTaste.shared.pull()`
     - calls `BunoRanker.shared.buildRows()`
     - resolves each BunoCand to a CatalogTitle: TMDB `/{kind}/{id}?append_to_response=external_ids,images&include_image_language=en,null`, then `TMDBClient.bunoTitle`; cache tmdb→CatalogTitle on disk
     - maps through `index?.entry(title)` for libraryItemID
     - returns `CatalogSection(id: "buno:<rowId>", name: title, items:)`.
   - Also sets ClientInfo name to "BunoFlix".
2. Mood picker: chips above the `buno:mood` section in `HomeView.catalogs`. Tap sets `BunoRanker.shared.mood`, then `model.homeStore.refreshExtraSections()`.
3. Record opens on the title page (`BunoTaste.recordOpen("movie:<tmdb>")`) and add a "Not interested" context action.
4. BunoFlix settings section in `Navigator/Screens/SettingsView.swift`:
   - keys (TMDB, SubDL, Trakt/Simkl client IDs and sign-in, ML URL/token)
   - row toggles, levers, sync status
   - Seerr/Radarr/Sonarr addresses (VPN + Funnel) and keys.
5. Moonbase watch parties with chat (plugin source cloned from `github.com/Moonfin-Client/Plugin`, `shared/WatchParty/*`). API under `/Moonfin/WatchParty/`, signed-in Jellyfin token; room calls also send header `X-Moonfin-Room-Token`:
   - `GET Config`, `GET Time` → `{server_time}`
   - `GET Rooms` → `{rooms:[{room_id,host_name,member_count,members_preview,phase,playback_state,content_title,has_pin,…}]}`
   - `POST Rooms {content_id (Jellyfin item id), pin?, guest_control_policy: host_only|guests_can_pause|everyone}` → `{room:RoomDto, token}`
   - `POST Join {code | room_id, pin?}` → `{room, token}`
   - `GET Rooms/{id}/events?cursor=N&wait=25` (long poll) → `{cursor, messages:[…]}`. Message types: `snapshot{room}`, `chat_history{messages}`, `chat{id,member_id,display_name,text,sent_at}`, `transport_command{command:{action play|pause|seek, position_seconds, execute_at, playback_state, countdown}}`, `notice`, `reaction`, `removed`, `room_closed`, `error`, `suggestions_update`.
   - `POST Rooms/{id}/messages {messages:[{type:"chat",text} | {type:"reaction",reaction: love|haha|wow|sad|fire|popcorn} | {type:"transport_request",action,position_seconds} | {type:"state_report",session_id,position_seconds,is_paused,is_ready,command_id,status: joining|ready|in_sync|catching_up|buffering|not_watching} | {type:"buffering"} | {type:"ping",client_sent_at}]}`
   - Host: `POST Rooms/{id}/stage {content_id}`, `start {position_seconds}`, `stop`, `close`, `policy`, `pin`, `promote`, `remove {member_id}`. Anyone: `leave`.
   - Invite page `GET /Moonfin/Party/{code}`. Moonfin's deep link: `moonfin://party?code=…&server=…&address=…`.
   - Player hook: Navigator `Navigator/Player/PlayerModel.swift`, `togglePlay()` / `seek(to:)` → send `transport_request` when in a party; apply `transport_command` to the engine at `execute_at`.
6. Ask Buno:
   - Rename "Ask Navigator" strings to "Ask Buno"; pug icon at `assets/images/ask_buno.png` in the Flutter repo.
   - Port scene finding from `lib/navigator/nav_scene.dart` and `ios/Runner/BunoAskChannel.swift` (`planScene`, `pickScene`, `rateChunk` FoundationModels prompts) into Navigator's Ask tools (`Packages/NavigatorKit/Sources/NavigatorKit/AskNavigatorTools.swift`, `Navigator/Ask/*`).
7. SubDL in the player's subtitle drawer (port `buno_subdl.dart`: search, download zip, upload to `POST /Videos/{id}/Subtitles`).
8. Server failover between `jellyfinVpn` and `jellyfinFunnel` (probe `/System/Info/Public`, first that answers), automatic sign-in, direct Seerr, Radarr/Sonarr tools, Trakt calendar, watch order. These are in Flutter `lib/personal/`.
9. Build → fix compile errors → publish. Swift 6 strict concurrency is on (SWIFT_VERSION 6.0):
   - keep Buno types `@MainActor`
   - pass only Data/URLRequest across tasks.

## Key Flutter file map
- Personal features: `lib/personal/` (ranker, taste, config, sync, net, subdl, arr, sonarr episodes, trakt calendar, watch order, autologin, health, settings screen).
- Navigator style: `lib/navigator/` (prefs, ui, glass, home, tab bar, ask, scene, party, zoom, launch, aurora).
- Player: `lib/ui/screens/playback/video_player_screen.dart` (huge). Track dialogs: `lib/ui/widgets/track_selector_dialog.dart`, `lib/ui/widgets/playback/track_picker.dart`.
- Design canvas for mockups: claude.ai artifact slug `492fbd99-c9d9-43e3-be0d-49498343a331`.
- Local tools used: Flutter 3.47.9 at `/home/claude/flutter-sdk` (`flutter analyze lib packages/design`).
