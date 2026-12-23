# Changelog

## Unreleased

- Deep bug hunt and two-round clean-room independent audit: fixed every P0, P1, and P2 bug across core lifecycle, concurrency, animations, media, PiP, input/shortcuts, diagnostics redaction, extension bridge, and packaging (including recursive lock deadlock removal in `MiniPlayer`, `PlayBar` occlusion state handling, sleep/wake display-link recovery, Stage Manager toast scoping, symmetric Scenes/SmartRules Undo/Redo, ObjC exception safety in `SoundFX`, and `FloorStageWindow` unification into `SolidStageWindow`)
- Instant window lifecycle: faster launch readiness without fixed sleeps, immediate auto-adoption of new browser windows with popup/auth exclusion, instant tab tear-off and merge-back, immediate close teardown, and auto-fit recovery when saved placeholders expire or a focused window closes externally
- Smoother: the search for a browser's small video window no longer holds the app for 7 to 29 ms every 2 seconds, a fast window has enough picture buffers for all the places that hold one, the song's name in the playing bar folds after a zoom and not in the middle of it, and the app no longer copies a picture in the first frame of a zoom
- Sharper: windows shown smaller than they are keep their detail, the window you zoom back into is at full resolution from the first frame, and Focus Mode and Split Focus never show a small saved picture or a stretched one
- What you type right after you zoom into a window arrives in that window
- The playing bar shows Spotify and other players as soon as they play. It waited up to 12 seconds, because macOS never sends the notice it listened for
- A chat app's notification sound no longer shows as music
- The Mac stays smooth with Chukki open: no screenshot of the wallpaper on each swipe between desktops, less drawing while a live window zooms, and fewer frames for the playing bar's equalizer
- Full screen starts at once, with no stretched pictures and no message
- Swap two windows: drag one over another and both choices show on it. Let go on its left half to stack, on its right half to swap: each takes the other's place and size. Hold Command to let it lie on top. Also Swap With in a window's menu and in Arrange
- Spotlight by a four or five-finger pinch, and another app's popover (dictation, for example), open on your screen while you work in a window, no longer unseen on the hidden display
- Chukki started behind the lock screen waits for you to unlock, no longer gives up on your windows after 10 seconds
- Another app's popover over the window you work in is always in its picture; sometimes it was there and you could not see it
- The player shows what played: a mailbox or chat you open after a video no longer takes the video's place there
- An invisible browser that a script starts to test a page no longer appears as a grey window
- Swipes in and out of the canvas no longer start a brightness fade on XDR screens, and the frames that were lost in it are back
- Closing the lid with Chukki open could freeze the whole Mac. The hidden display that macOS got stuck on now goes while the lid is still closing (on MacBooks with a lid angle sensor), and is back by the time you have unlocked, or a moment later
- Swipes between desktops lose far fewer frames (about 2% late, over 5% before): your live windows share one hidden display, where each had its own. The first full-screen video now takes about 3 seconds to open, and the other windows pause while it plays
- Swipes between desktops are smoother: a swipe is no longer taken for a Spotlight pinch, and no window is covered or slowed down before the swipe has ended
- Coming back to the canvas after a while shows your windows at once, no longer a grey box first
- Settings: quiet lines and readable buttons again (they were nearly white), and choices and buttons in the rounded shape of today's macOS
- Report Issue, the tour and the first-run card: buttons of one size and shape, a hint that looks like a hint, no overlapping cards, shorter texts
- Windows go back to their right place when you quit just after a screen changed size
- Each icon has one meaning: Scenes, the last icon of a scene, Swap With and two locks looked like other commands
- The windows beside a narrow window blur as you zoom in, not after you land
- A window whose size just changed no longer shows a white strip at its right
- At launch each window's own picture is there within a moment, in place of a grey card for 4 to 5 seconds
- New theme "Desktop": your own Mac desktop picture behind your windows, sharp and in its place, in a window and in full screen
- Private names stay out of the log, and a report with your names can no longer be sent after you ticked Redact again
- Massive memory and energy crush: single-plane native 4K photo backdrops (~166 MB saved per world, 0 MB persistent VRAM), zero-bitmap `SolidStageWindow` lids, capped swatch and snapshot caches, and pressure-adaptive FPS shedding under heavy system load (steady-state live footprint dropped to `67 MB` with `0.0-0.1%` idle CPU and `610.6 MB` WindowServer RSS across 8 heavy public browser windows)
- Curated 18 themes and "Your Images" custom backgrounds: removed the 7 blurry worlds and their 6 1080p plates (keeping `Thar`, `Taj`, `Borealis`, `Spiti`, `Citadel`, and 13 classics), added up to 50 removable custom backgrounds with drag-and-drop import, EXIF-aware <= 4K HEIC storage, 64 MB / 20,000 px import limits, and isolated background import queue, and cleaned up Appearance controls per theme capability
- Browser isolation and player reliability: restored `canInspectBrowserDOM`, explicit `PlayBar` clicks/seeks, and unfocused multi-tab `lookKeys()` polling (51/52 real Chrome player checks passing), and inherited `disabledBrowsers` from host browsers to `<browser>.app.*` web-app shims
- Upgrade and install safety: `scripts/install-from-source.sh` replaces `Contents` inside the existing `.app` inode so removed resources never trip `codesign --verify --deep --strict` while preserving macOS permissions

## 1.6.0

- Sub-10 ms typing & interaction responsiveness: eliminates quiet-browser AX poisoning and PWA-to-host audio spillover, removes 4 Hz `SCStream` downshifts (`queueDepth = 5` on live 120 Hz streams), upgrades `Tile` frame detection to full-point-density 64-band digests (64/64 `2×12 px` caret detection on `3456×2234`, avg `0.78 ms`), presents the newest frame immediately on wake, caches steady-state TCC/LaunchServices checks off-main (`0.095 ms`), quantizes `PlayBar` symbol morphs, and isolates parallax springs
- Media & focus crispness fixes: prevents silent multi-tab browser windows from appearing in `PlayBar` when a sibling web app plays audio, blocks `< 3 s` non-player blips from pinning `playHeld`, captures full 2× Retina covers for `.shared` paused web apps, raises medium-small overview tiles to `0.5x` Retina from `20%` scale, starts focused target stream upgrades at `t = 0 ms` of the flight, and fires a one-shot 2× Retina screenshot pre-warm so zooming tiny tiles sharpens immediately
- 24 native-Retina worlds across Minimal, Craft, 3D Worlds, and Light categories (`Taj`, `Borealis`, `Thar`, `Spiti`, `Kolar`, `Khadi`, `Horizon`, `Caustic`, `Matcha`, `Limestone` via Apple MetalFX 4K Spatial Scaler + 16-tap Bicubic Catmull-Rom + FidelityFX CAS over bundled HEIC cinema plates; `Citadel` and `Kintsugi` as analytical 4K 2×2 RGSS 3D Metal shaders; `Ember`, `Tide`, and `Dawn` at 1:1 Retina resolution), Retina-parallel spring parallax, 8 deterministic variants per world, live light-angle relighting, single-world 128 MB cache, and 8 MB swatch LRU cache
- End-to-end `Help > Report Issue…` diagnostics sheet (also in `Settings > General` and the command-pill `⋯` menu): collects logs, crash reports, display topology, resource/energy metrics, MetalFX status, browser/audio/bridge state, and sanitized layout/scenes snapshots into a privacy-scrubbed ZIP (zero subprocesses), with Copy Summary, Save ZIP, Share, and prefilled GitHub Issue actions plus automatic temp-file cleanup on close or quit
- The tour answers your real four-finger tap, pinch, scroll and shortcuts on its own small desk, searches as you type, and a click in its card no longer closes it
- 5-chapter interactive onboarding tour (`Help > Interactive Tour…`, Settings > General, and the zero-windows card) with smart defaults enabling all 7 supported browsers
- Procedural 0-KB acoustic cues (`SoundFX`) and consolidated 45 ms trackpad haptics with audition controls in Settings
- Redesigned 5-pane Settings window (684 pt): world category pills, gated world-tuning controls, expandable Canvas sections with zero overlap, live memory readout, and concrete Light/Dark accent contrast
- Instant CoreAudio per-process media detection, local-only Music and Spotify macOS 15.4+ metadata and artwork, crisp 160×160 Retina covers, and launcher-hosted browser audio helper matching (27/27 player checks passing)
- Multi-browser and persistence reliability: locale-independent AX menu matching, Safari/Firefox/Dia tab indexing, pre-existing Dia Private window detection, hardened PiP, ~1.2 s DRM black-video Rescue toast (`autoRescueDRM` opt-in), zero-rate stream guards, 2 MB coalesced log rotation, and atomic `.bak` layout and scenes backups
- Display safety: granting the permissions while Chukki runs goes full screen first and makes the hidden displays after the 2.6 s quiet time, and choosing fewer live windows no longer moves the hidden displays that stay or ends several at once; the green button and Control-Command-F wait for the same quiet time
- Docs and website: new README and website copy, pictures, and tour recording for 1.6.0

## 1.5.0

- Seven-browser support: works directly with Google Chrome, Safari, Safari Technology Preview, Firefox, Brave, Microsoft Edge, and Dia, with consistent browser icons across every tile and Focus Mode header
- Floating glass `+` launcher: switch browsers, launch any profile or web app, open private/incognito windows inline, and filter instantly from one compact popover
- Per-browser Settings selector: toggle each installed browser individually in `Settings > Canvas > Browsers` with live running indicators, an active-count pill, an empty-set guard, and automatic rescue of staged windows when a browser is turned off
- Native video PiP and seek fixes: keeps native browser video Picture-in-Picture (including Firefox) floating smoothly with live hover, seek, and resize while keeping non-video Document PiP on stage to avoid Space switches
- Vertically centered inputs with icons: aligns text, placeholders, and active carets vertically with leading icons in the `+` launcher, Switcher, and Scenes panel
- Media, Split-View, and display fixes: fixes Split-View pair resizing, Dia cold-start flags, Safari TP mute-all, the 15 s SoundWatch delay, early-pause PlayBar retention, Focus Bar play/pause, main-screen grey lid overlay, and small-tile monogram hover flicker
- Multi-browser fixes: page titles about incognito no longer mark a window private, a private window asked of a closed browser is never a normal one, Split-View halves are not stretched, a silent window is not shown as playing, Pause and Play reach a tab behind, the playing bar notices sooner that a page stopped, and the launcher's search field and long profile lists work with mouse and arrow keys
- Docs and site: updates README and website copy for multi-browser support and per-browser toggles

## 1.4.0

- Lid-close and wake stability: stops capture streams on sleep and never drops the hidden displays until the lid is open, a real hardware display is online, and the wake window has passed, preventing blank screens and WindowServer hangs
- Halftone theme Space swipes: pre-bakes Halftone cells at native Retina resolution with smooth linear/trilinear filtering so swiping between desktops stays crisp with no moire flicker
- Top-center command pill and unified chrome: promotes All Windows and Magic Fit to the top pill with dropdowns anchored below it, streamlines tile strips, adds the unified Focus Bar, and refines Near-Full backdrop blur
- Smoother Focus Mode morphs and Scenes polish: always wakes the display link for camera flights, cancels competing animations on rapid reversals, fixes Scenes header icon and text alignment, and keeps Halftone, Settings, and Split-View crisp
- Picture-in-Picture fixes: restores Hide Video behavior, keeps the live mouse pointer visible inside PiP, adds a floating drag pill, and prevents Space bounces when switching tabs during a call
- Lower energy and smaller app: adaptive idle downshift, zero-wakeup pointer rest, throttled off-space polling, resource/energy logging, and a smaller signed app and DMG
- Display safety, bridge hardening, and architecture cleanup: gates the Settings full-screen toggle on the 2.6 s display quiet rule, removes unrelated Chrome window ID matching in the optional extension bridge, adds token-authenticated handshakes, guards tileless media keys, switches Settings listeners and call sites to typed `SettingKey`, and extracts media and settings dispatch modules
- Build ID and docs: stamps the short git commit hash as `CFBundleVersion` in Settings > General, refreshes README and site screenshots/tour, lists Kannada first, and explains the Chukki name

## 1.3.0

- Tab-scoped Switcher (Control-Option-K): switch between All, Windows, and Tabs (Tab cycles, Command-1 to 3 jump) and jump straight to any individual browser tab
- Scenes (Control-Option-J): save and restore named layouts, stacks, colours, and Always-Live pins with reboot-resilient window matching, mini-map previews, and Undo
- Quick Split-View Pair Focus (Control-Option-D, swap Control-Option-X): focus two windows side by side with an interactive center seam that snaps between 50/50, 65/35, and 35/65 with haptics
- Smart rules and domain auto-stacking: opt-in toggles in `Settings > Canvas` for media, domain, and profile colour rules, custom rules, and `Arrange > Apply Smart Rules`
- Multi-browser engine support: choose Chromium, Chromium+Safari, or All (adds Firefox and Zen) in `Settings > Canvas > Browser engines`
- Opt-in local extension bridge: off by default; when enabled in Settings, connects to the bundled browser companion over an owner-only local Unix socket with zero network exposure

## 1.2.0

- Zen Mode (Control-Option-Z): fold the toolbar, map, and playing bar into one frosted capsule at the bottom center, and click or press the shortcut to expand back
- Always-Live windows: pin up to `liveWindows - 1` windows from the title bar so key videos or dashboards stay live while you work elsewhere
- Split lock controls (Control-Option-L): lock pan, zoom, and arrange independently while keeping four-finger tap-to-focus active
- Smoother Focus Mode and Dock-like bottom edge: direct transitions between narrow and full-screen sizes without flashing the wrong layout, a 0.55 s Dock-like hold along the bottom edge so bars stay out of Chrome's bottom UI, and an optional centered bottom toolbar (`Settings > Canvas > Toolbar position`) for vertical tabs
- Music bar and stack stability: keeps album art and song titles across players, preserves scroll focus on track changes, unifies MiniPlayer pause, fixes narrow 2-card stacks and stacked Focus exit, and docks the stack count badge
- 120 fps scaling and UI polish: viewport-culled canvas built for hundreds of windows, Spotlight-style switcher, Snaps default haptics, instant menus, and refreshed README and website screenshots

## 1.1.3

- Swiping between desktops stays smooth: Chukki now waits briefly before covering or slowing hidden windows, and stops its display clock right away when out of sight
- Waiting windows that paused at a low resolution sharpen once at rest even off screen, so jumping to an unvisited window finds it crisp
- Closed windows release their hidden covers right away and clean up tracked floating windows

## 1.1.2

- The highlight on the small arrow beside the lock is a clean shape again, and no longer runs into the lock
- No more haptic taps you didn't ask for. Resting two fingers on the trackpad with the view locked could set one off, and so could a tiny pinch at 100% zoom.

## 1.1.1

- After an update, Chukki tells you which version you have now

## 1.1.0

- Chukki looks for a new release on GitHub once a day, and updates itself when you click Update. Chukki > Check for Updates asks at once. You can turn the daily check off in Settings > General.
- An update is installed only if it is signed with Chukki's own certificate, so macOS keeps both permissions
- When you quit, your Chrome windows are back on your desktop in under a second. They could take up to 10 seconds.
- New pictures and a short tour in the README

## 1.0.0

The first public release.

- Live Chrome windows on an infinite canvas, with panning, zooming and four-finger tap
- Work in any window without leaving the canvas
- Stacks, five layouts, a focus mode and keyboard shortcuts for everything
- A music bar with play, next, seek and an equalizer
- A mini player for videos
- 12 themes
