# Changelog

## 1.16.0

### Better

- Resize both windows of an open Split live while you drag the seam: one grows as the other shrinks, and the pages lay themselves out as you go. The seam is at your hand on every frame, no picture is scaled, and no background shows, also on a click on the handle. The seam stays where you leave it, at any ratio, with a soft pull at 35 / 65, 50 / 50 and 65 / 35
- Show a window at its new size in 40 to 100 ms, not after 0.4 to 0.6 s: a new Split, a smaller Window Size and the way out of Focus waited for a second picture that a still page never sends
- Start on the screen you put the canvas on last. It always started on the fastest one, also when you work on a 4K screen beside a laptop
- Keep every window's size when you move the canvas to a larger screen. Full-size windows grew in place and lay over each other
- Give Zen Mode an icon of its own, a bar that goes up. It had the crossed-out eye of Hide Contents, so a wrong press before a call could leave a page in sight
- Keep the Split handle in sight and under your hand: it grows under the pointer with a line along the whole seam, the buttons sit below it, and a drag shows the ratio alone. The bar stays while its menu is open. VoiceOver can move the seam
- Open Tab Drawer and New Window Launcher instantaneously on frame 0 (matching `⌘K` Switcher), keeping fast subtle exit fades
- Trim daily hover, dwell, and transition waits: Focus top-edge dwell `0.50 → 0.25 s`, Focus bar linger `0.9/1.4 → 0.6 s`, entry breadcrumb settle `1.8 → 0.6 s`, Command Pill overshoot defer `0.45/0.26 → 0.22/0.20 s`, Hide Contents frost `0.40/0.32 → 0.18/0.14 s`, and Arrange stagger `8 → 0 ms`
- Match macOS fullscreen's 3-dot titlebar backdrop and hide its hairline separator across Overview, Desktop Glass, and solid Focus/Split modes (`titlebarSeparatorStyle = .none`, `.autoHideMenuBar` + `.autoHideToolbar` presentation options), and hide/cancel the top-center grabber and top-edge dwell while the fullscreen menu bar is revealed
- Support `⌥⇧↩` in Switcher Quick Open to open a URL/search in a private Split window when supported
- Clean up obsolete plan, review, and history comments across `Sources/` and `tests/offscreen/` and align `DESIGN.md` motion notes

### Fixed

- Stop browser windows from showing up on another screen, and a tap from throwing you out of a window, after you move the canvas from one screen to another: macOS put the hidden display back at an old place for 3 s
- Use the full height of a 4K screen at its native scale: macOS started the hidden display at `1344 x 1512` in place of `3920 x 4410`, and every window stopped at that height
- Keep zones, splits, the order of stacks and each window's own size in a saved Scene, and keep no word of a private page in it
- Put a window back on Escape in the middle of a drag, hold the menu keys while you drag, close an open Stack or Split before an Undo changes the canvas, and keep Live Cutouts of windows that are not open yet
- Hide a window for a screen share that you had shown in a hidden Zone
- Leave a new Split where you drop it, and bring the canvas back with the Dock icon when it is on another desktop
- Keep the words of Cancel, Park, Update and Stop readable under the pointer, and small words on a sheet over a white page
- Fix Switcher Quick Open `⇧↩` (Private/Incognito) and `⌥↩` (Split) / `↩` (New Window) opening normal tabs in running browsers: launch with `createsNewApplicationInstance = true` so Chromium/Gecko browsers honor `--incognito` / `--new-window` / `--inprivate` / `-private-window` / `-new-window` flags, handle `insertLineBreak:` in Switcher and New Window Launcher, arm full pending-window state, and never silently downgrade private requests to normal windows or close a source tab/browser swap on a refused private launch
- Fix Option+Hover and Option+Control+Hover Quick Peek flicker on every mouse move: ignore Quick Peek during its own tile hit-test, preserve the open preview card while moving inside it or its `"Click to open"` strip, preserve crisp shared screenshots, require pure Option (`isPureOptionHeld`) so `⌃⌥`/`⌘⌥`/`⇧⌥` never trigger Quick Peek, guard against `newWindowPopover`, camera flights, and hidden stack cards, dismiss on `hotKey`/`keyDown`, and keep Escape suppression until Option itself is released
- Fix View menu checkmarks and responder shadowing: remove `@objc` from `CanvasView.toggleMeter()` so `Show Frame Rate` validates through `AppDelegate` with a live tick and debug-mode visibility, add `Zen Mode` checkmark state, and validate `stackPicks` and `goVideo` in `CanvasView.validateMenuItem`
- Reset `adaptRetryScheduled` before checking `deferredSetLive` in `CanvasView+Stage.swift` so clearing `deferredSetLive` mid-wait never stalls future display-adapt retries
- Fix focus, hover, selection, and overview rings cutting across Stack/Split `"Show all"` opener pills and overlapping foreground tiles by keeping ring `zPosition` at `0` between the tile layers and pile strips (`topLayerForRing` / `ensurePileStripsAboveLayers`)
- Isolate offscreen tests from the host VM's screen size (`1024x768` CI runner) in `tests/offscreen/prepare.py` so `NSWindow.didChangeScreenNotification` never overwrites the canonical `1728x1085` `tileSize`

## 1.15.0

### Better

- Add a top-center dual-tone indicator (`48 x 3.5 pt` pill) in Focus Mode, normal zoomed-in canvas mode, Stack cards, Zen Mode, and Split Focus (with a `1.8 s` entry breadcrumb, proximity nudge, `0.22 s` hover dwell, `0 ms` click reveal, immediate fade-out click pass-through, VoiceOver button semantics, Reduce Motion / Increase Contrast / solid-material support, and collision guards for Recording Pill, Wipe Compare, and Cutout Crop)
- Upgrade the Split Focus center seam grip (`3.5 x 48 pt` dual-tone handle) with immediate tile-exit hover handoff, a `⋯` More menu button on the Split Bar, a slimmed `164 pt` 4-button primary pill, and top-edge exclusion so the top-center indicator never wakes the center Split popover
- Animate Split Focus ratio transitions (`50/50`, `65/35`, `35/65`) and seam dragging on a coupled 120 Hz spring (`SplitGlide`) with live 1:1 rubber-banded dragging, momentum projection snap, zero black gap, and aspect-locked surfaces so switching ratios never jumps or flashes
- Retain Working View (`WorkingScope`) after filling a subset of windows or filling a Zone: survives clearing selection, Focus, Split, Stack, and Page Full, shows a quiet `26 pt` glass breadcrumb chip (`"<label> · All ↗"`), lets four-finger tap toggle cleanly between Focus and your zoomed/Working View without ever resetting zoom out to All Windows, and exits to all windows via `All Windows`, `"All ↗"`, or `0.80×` pinch-out / panning away
- Add Zone `Fill Screen`, hover-only header `Fill` / `Hide` pills, and a curated bottom `Zone Action Bar` (`Fill Screen`, `Arrange ▾`, `Colour ▾`, `Hide/Show`, `⋯`, `×`) with 1-step Undo and guaranteed Zone header clearance above top-row tile strips at every zoom level
- Trim unnecessary backing stores and background work: single-copy IOSurface freeze lifecycle (preserving full Retina resolution on focused and Split tiles while capping background tiles at `1280 px`), lower Metal `direct` drawable count on battery/static video with off-main idle memory relief, active-only grid bitmap cache, capped `1024 px` smooth theme backdrops, bounded `Song` AX walks, `50 MB / 3 day` `perf/` rotation cap, and pooled single-capsule `PickBar` reuse
- Harden WindowServer and macOS lifecycle safety: off-main `SystemPrefsCache` (with fast Stage Manager refresh and follow-up completion ordering across accessibility, VoiceOver, trackpad swipe, and Spotlight reads), serialized `DisplayGate` transaction queue with drop callbacks (`onDrop`) and reliable dying-stage retries, calm lock/screensaver/session teardown with immediate falling-lid drain preemption and ghost-wake latching, conservative `pagesOut` verification before display/full-screen/quit changes (using `axFull` so timeouts never cache as `false`), clamshell external-monitor support for full-screen toggles and quit (without blocking full-screen exit on retiring displays), velocity-confirmed `70°–95°` lid fall, tilted/shut-lid launch placeholder/layout protection, stray panel 3-failure / `5 s` retry backoff on a dedicated `.utility` AX queue, screenshot-corner stage anchoring, dynamic `stageHz` refresh, and Emoji & Symbols picker reliability
- Polish 4-tier ring-first tile chrome and simplify overlays across Settings, Shortcut Sheet, Focus Bar, Filter Lens, Tab Drawer, Play Bar, Mini Player, Live Cutout crop, Wipe Compare, Page Watch, and Zen Mode

### Fixed

- Keep concealed (`Hidden`) frost overlays sized 1:1 with split pane bounds across Split Focus entry, ratio transitions (`50/50`, `65/35`, `35/65`), seam dragging, and Split exit so hidden Split halves never shrink into the bottom-left corner over black space
- Keep the top-center Command Pill and grabber strictly outside and above zoomed-in tiles (and flush at the very top edge in Fullscreen Focus Mode) by measuring external full-screen menu-bar overlap against the window's top edge rather than double-counting the permanent hardware notch strip, docking the revealed Command Pill inside the top strip lane above the tile, and truncating tile titles cleanly `12 pt` before the top bar or grabber
- Make four-finger tap a pure Focus ↔ Zoomed/Working View toggle that preserves your zoomed canvas view indefinitely instead of resetting out to All Windows on a second tap
- Release idle memory after Focus, Split and Exposé: deep sleep now downscales oversized full-resolution freeze pictures off the main thread and hands freed pages back to the system, brief desktop peeks re-arm it, surface snapshots hand their buffer to the image without a second copy, and the hidden grid bitmap, Tile Snap budget, Quick Peek shared picture and cached Split seam are let go
- Stop Chrome's own popovers (Extensions, Profile, Downloads, address bar suggestions) from closing when the pointer re-enters the window or a toolbar click lands, and catch the auto-hiding full-screen menu bar when the pointer leaves at the top edge
- Keep bottom bars apart: toasts lift above the Selection Bar, Zone Action Bar and Working View chip, and the Play Bar shrinks back when any of them appears
- Keep zoomed-in Stack badges, the Zen Pill and cramped Stack/Split openers clear of the top bar, the tile's tabs and the tile's bottom edge, and keep the top-center grabber and Split seam handle visible under Reduce Transparency
- Cancel Zone, Split seam, Live Cutout, Wipe Compare and drop drags cleanly when the app loses focus or a mouse-up goes missing; let Stack openers, resize corners and moved-out cards inside a Zone take their own clicks; respect Layout Lock on Zone header drags; close a modal before the overlay under it on Escape; and make Fit All leave Focus, Stack fan, Split and Page Full first
- Keep Zones intact when Arrange or Magic Fit runs on Select All or on a selection that spans several Zones, and hide Wipe Compare from the menu of a Split whose halves are hidden
- Serialize the lid-open hidden display through the display transaction queue so it never lands inside another display change's quiet window, and briefly defer virtual-display creation (up to `1.5 s`) while actively panning or flying so startup never hitches under your fingers
- Fix share-hidden Zones immediately re-hiding when a browser call stops sharing while a non-conferencing microphone app (such as dictation) is active by limiting desktop-call auto-hide to known conferencing/screen-share apps, and clear a Zone's auto-hide ownership when its hidden tiles are manually revealed
- Keep Fill Screen compact when a Zone sits beside standalone windows by scaling Zone members inside their sub-cell rather than falling back to an unscaled 25% grid
- Fix a Swift exclusivity crash when dragging the Split divider, show the left-right resize cursor with a wider center handle grab zone, make Split Focus entry atomic in one transaction with pre-sized hidden panes (eliminating background/strip flicker on both live and hidden splits), and keep the zoomed-out Split focus ring drawn cleanly above both halves
- Restore clicks across Settings disclosure rows, Help buttons, presets, and delete buttons by moving `.allowsHitTesting(false)` inside the focus-ring overlay
- Keep the top Command Pill, Zen Pill, and Focus Bar at the exact same `34 pt` height and `16 pt` top inset across Overview, Near-Full Focus, Zen Mode, and Fullscreen Focus (with the resting Near-Full grabber centered in the top lane and hidden while the full-screen menu bar reveals), keep inset floating hover pills strictly in place with no downward drop, hide all Overview-only chrome (Minimap, Clock, Working View chip, Selection Bar, Zone Action Bar, and Filter Lens) on any focused, Split, Zen, or `>= 72%` single-tile zoom even while hovering top-edge controls, match Working View counts to visible non-buried windows (counting Split halves as 2), match Working View chip glass/hairline/motion optics, morph Canvas Zones continuously at 120 Hz across zoom with smooth width/height ramps, constant screen-space header size, and hover-stable heights, and make Zone Fill and Zone Arrange (Fill Screen / Grid) strictly centered and idempotent
- Stop Magic Fit / Arrange from scrambling Zones with mismatched tile sizes and giant empty voids when switching out of Fill Screen: normalize tile zooms to `1.0` on Grid, Profile, Around, and Recent (preserving Split pair proportions and restoring previous Fill sizes, Zones, Working Scope, and camera on Undo/Redo), unify targeting across Toolbar Magic Fit, Selection Bar, Zone Action Bar, menus, and hotkeys, keep arranged/filled selections clear of unrelated Zones, clear Working Scope when filling all windows via a single covering Zone, dismiss selected Zones on Escape, refresh Zone/Working Scope counts on window open/close, ignore clicks on faded-out tiny Zone headers, and enforce a `4 pt` drag dead-zone on Zone headers
- Fix marquee drag-selection and visual selection state for hidden/concealed windows (both standalone and Split pairs): raise `PickMark` above `Frost` so the blue selection ring and checkmark appear clearly while keeping contents frosted and redacted, and defer empty-interior Zone clicks until `mouseUp` so dragging inside a Zone starts a marquee box
- Eliminate 250 ms Core Animation drag lag in Wipe Compare (and any `Chrome.still("frame")` layer) by disabling `"position"` and `"bounds"` alongside `"frame"` and wrapping `layoutCurtain()` in `CATransaction.setDisableActions(true)` for 1:1 cursor lock
- Promote both compared tiles to full `1.0x` Retina LOD when launching Wipe Compare from zoomed-out Overview (unlid if suspended, linear Retina scaling, clear `.shared` still screenshots immediately if a tile unpauses, and restore normal Overview LOD on dismiss) so neither half looks blurry or frozen
- Inset hovered lower-tile header strips inside the tile and elevate `strip.zPosition` above sibling/upper layers whenever clearance above is tight so hovered headers never slide behind upper tiles
- Keep zoomed-out playing video (standalone and Split halves) smooth at full display rate on AC (`60 fps` on battery) without `24/30 fps` cadence oscillation or Overview idle throttling, while keeping hidden stacked cards at `1 fps` and static tiles idle-capped
- Show `Split` / `Open Split` and `Wipe Compare…` in the multi-select right-click menu when 2 windows are selected, and align the View menu Split title with the selection bar
- Add a `Top menu indicator` toggle (default on) in Settings → Canvas to show or hide the top-center and Split seam indicators
- Keep pinned Live Cutouts updating live in Focus Mode (including when Live Windows is set to `1`) by protecting cutout source tiles from suspension, lidding, and Power Saver, temporarily expanding stage live slots (`1 -> 2`, `<= 2 -> 4`) while cutouts are active, throttling offscreen cutout sources to a calm battery-friendly rate (`0.75x`, `12 fps` battery / `24 fps` AC), and showing an honest orange paused indicator if the 4-slot hardware cap is exceeded
- Stop Split Focus and Stack `PageFull` video from dropping to `1 fps` by ensuring a hidden `SplitSeamView` or stack card rule never marks the active `PageFull` window occluded
- Keep zoomed-out Split tile headers frameless when there is open space above and size colliding floating header pills tightly around visible titles instead of showing wide empty dark blocks
- Pass hover, clicks, and trackpad gestures (including two-finger swipe to dismiss) through to macOS Notification Center banners, screenshot thumbnails, Control Center, and other floating overlays generically via pixel-exact WindowServer hit-testing with scroll-gesture probes, hover-gap hysteresis, and visibility/`pageExiting` guards so hidden or transitioning windows never falsely release focus
- Keep `--selfcheck` and offscreen test defaults in memory (`MemoryDefaults`) and clean up offscreen plists on exit so builds and tests never leave orphaned `.plist` files in `~/Library/Preferences/`

## 1.14.0

### Better

- Replace the last native `NSAlert` modals with Chukki-native UI: inline editing directly on Zone headers (including double-click rename) and a reusable, non-blocking `GlassPrompt` sheet with inline validation for Custom Window Size
- Add progressive zoomed-out LOD for tile strips, split-pair handles, selection checkmarks, and Zone headers: hide cramped/colliding strips at rest (revealing a clean glass pill on hover/focus), hide truncated titles below `44 pt` so bare ellipses never render, tuck colliding split handles inside the bottom edge, use a uniform `20 pt` selection checkmark (hidden below `72 pt`), and stop Zone boxes from ballooning above hidden micro-zoom strips
- Speed up global shortcut rescue and input latency: race-free launcher rescue with fast per-PID cached Accessibility moves (removing the unconditional `250 ms` wait and double-toggle default), `30 s` cached Spotlight shortcut checks, immediate `NSEvent.modifierFlags` fast-path for screenshot chords, async bar logging, `4 ms` initial focus polling, `25 ms` active-pause wake tiers (preserving `80 ms` deep-idle cap), and lock-free direct key timestamps replacing macOS's `0.5 s` delayed `CGEventSource` typing check
- Smooth zoom-out and Overview efficiency: defer Overview activation and `afterFlight` callbacks until landing, skip throwaway backdrop rebuilds while entering full screen, cap quiet Overview tiles after `3 s` idle (`10 fps` battery / `15 fps` AC, preserving focus-loss grace), and lengthen large reflow liveness timeouts to `0.55 s` while keeping direct Metal idle drawables across brief pauses
- Polish micro-interactions and animations: center-anchored reload button spin, GPU transform scaling for optimistic Focus Mode morphs, horizontal hover-plate glide across strip buttons, instant close-button and Tab Drawer row feedback, interruptible Tab Drawer / PiP bar transitions, corner-anchored MiniPlayer exit, and smooth toast cross-replacement

### Fixed

- Route macOS Emoji & Symbols picker selections (`Ctrl+Cmd+Space` and `Fn+E`) reliably into the active browser tile using a transient-marked pasteboard write (all three standard transient markers) with spaced `12 ms` private-state `Cmd+V` and clipboard restore, widen capture immediately at `t=0`, hold Input Method overlays under pointer checks, and skip `clickFocus` while popups/overlays are open
- Prevent WindowServer deadlock risks across screensaver, fast user switching (`sessionDidResignActiveNotification`), and MacBooks without a lid-angle sensor via calm preventive teardown respecting the `2.6 s` `DisplayGate` quiet window (never tearing down while displays are asleep) and shorter `8 s` lock teardown delay
- Track auto-hidden Zone windows per tile so ending a call or screen share never unhides manually concealed windows, detect muted-mic browser sharing and active non-browser desktop calls, make Zone membership group-atomic across Stacks and Split Pairs, reject Zone conceal before mutating when a member owns Page Full, and keep saved Zones hidden when no live tiles exist on canvas
- Make Magic Fit, Arrange, Undo, resize, drag, split, Fit All, Scenes, and Filter Lens respect Canvas Zones so tiles stay grouped, Zone bounds refit cleanly, Undo/Scenes restore Zone rects, empty-match Zones dim under Filter Lens, and starting Wipe Compare resets Filter Lens
- Keep Live Cutouts and Wipe Compare updating live while scrolling by excluding visible cutout tiles and active comparisons from direct Metal bypass and reading `latestSurface(for:)`, hide cutouts during Page Full, transiently adapt cutout aspect when a source tile resizes, redact incognito window titles from screenshot/recording filenames, keep incognito cutouts session-only in memory, and hide Chrome PiP when its source window is concealed
- Move the overview-idle `wake()` check outside `Tile.lock` in `report()` with guards against waking non-reconfigurable tiles, defer `foreignOver` until after raise on shared stage places, keep `handWatch` cursor refreshes throttled, prune exited PID AX queues, cache floating-pill styles, and tighten offscreen test-harness tripwires (`prepare.py`)

## 1.13.4

### Better

- Hide the top-center Command Pill (and Zen Pill) dynamically as you zoom into a window (45% enter / 42% hysteresis) and on frame 0 of Focus Mode entry, revealing smoothly as you zoom out or dwell over the top-center zone
- Upgrade floating chrome transitions (Command Pill, Focus Bar, Zen Pill, Map, PlayBar) to a crisp, compositor-only origin-anchored scale (`0.97`), tighter vertical slide, and opacity fade with zero live CoreImage blur passes during animation (skipped under Reduce Motion)
- Tighten interaction latency across the canvas: instant frame-0 hover-in, focus ring, snap guide, and header icon scrub (`100 ms` hover-out), snappier press (`35 ms`), popover/bar timings, and zero-bounce spatial springs/camera flights (`0.16–0.215 s`, damping `0.955`), frame-0 tile/resize/marquee drag response (`2.5 pt` threshold), `350 ms` initial tooltip delay, and early browser pre-activation at 95% of camera flight progress
- Match Live Cutout floating hover pills to PiP styling, button sizing (`24x22` pt), and order (`crop`, `pip.exit`, `xmark`) with smooth 4 pt hover slide, resize/hand cursors, and click pass-through on transparent header wings

### Fixed

- Allow floating PiP and MiniPlayer windows to be dragged and kept anywhere on screen (instead of snapping back to one of the four corners), preserving relative placement across window resizes and keeping `"Move to next corner"` to return to corner snapping
- Shift top-anchored canvas chrome (Focus Bar, Command Pill, Zen Pill, Top-Right Map, Clock, Filter Lens Bar, Recording Pill, and toasts) smoothly below macOS's revealed auto-hide menu bar and full-screen titlebar strip (`NSToolbarFullScreenWindow`), and return them cleanly when it retracts
- Detect macOS 27 bottom-right screenshot preview thumbnails accurately (accepting real 2448-byte backed thumbnails while rejecting 0-byte ghosts and full-screen backdrops), release tile focus cleanly on screenshots without auto-reentry snapping you back onto the hidden stage, activate Chukki so the HUD and thumbnail stay on your real display, and pre-focus/raise whichever tile an external drag hovers over across Focus, Page Full, Split, Near-Full, and Overview modes
- Rescue global shortcut overlay panels opened on the hidden display within `~30 ms` by probing on both shortcut modifier press and release (including while parked on the canvas), checking activated external apps faster (`30 ms` first probe), and holding `backIn` briefly during panel handoff so the pointer never bounces back into a tile while the panel moves onto your screen
- Keep macOS Emoji & Symbols picker selections routed into the active browser tile by recognizing Input Method overlays alongside tiles (including `Fn+E` and adjacent popovers), avoiding pointer exit on Input Method activation, redirecting `Edit > Emoji & Symbols` to the active tile, and forwarding any emoji committed to the canvas via a transient clipboard write that restores afterward
- Measure only `testDigestChange` after warmup using the median of 64 iterations in the Retina digest self-check so shared CI runner preemption spikes no longer cause false `< 5 ms` failures
- Keep anchored browser toolbar dropdowns and popovers (Profile Switcher, Extensions dropdown, extension popups, and site bubbles) open on stage instead of misclassifying them as detached tab tear-offs and moving them off the hidden display, and preserve their capture while dragging or selecting inside them
- Keep Chukki's already-visible top chrome on screen when pressing `Command-Shift-3/4/5` from the canvas (only suppressing chrome when exiting a tile or PiP), keep open tile menus captured across `Command-Shift-3/4` exits, and activate Chukki only on `Command-Shift-5` so its HUD stays on your real display
- Avoid WindowServer deadlocks across screen lock, display sleep, and lid close by never tearing down a virtual display while displays are asleep, keeping browser hiding outside the `2.6 s` teardown quiet window, calmly removing the virtual display after `18 s` of sustained lock while displays are still awake, skipping ghost notification wakes while locked, pre-warming behind the lock screen on real human input or lid open, and waking `lidBack` on the exact quiet deadline
- Anchor Live Cutout resizing strictly against canvas margins so resizing toward an edge never shifts the opposite edge, and bound drag-throw inertia so brief or stalled drags never launch cards into a corner
- Return a concrete accepted `NSDragOperation` on frame 0 of external drags in `draggingEntered` / `draggingUpdated`, poll capture completion every `0.12 s`, arm the bottom-right thumbnail watcher on both fast and standard capture exits, and recognize narrow strip thumbnails (`>= 50x45`, excluding wide toolbar pills) so macOS screenshot thumbnails can be selected and dragged directly onto tiles
- Preserve exact Live Cutout inner-picture aspect ratio (`0.2`–`8.0`) across creation, drag, anchored resize, free-to-locked snap, recrop, and restore, and map the crop-to-card spring uniformly onto the inner picture rect
- Fix Live Cutout `Adjust Crop` and crop-overlay overlap scenarios: hide floating cutouts while cropping and restore them cleanly on cancel/commit, bring buried stack cards to the top, dismiss conflicting overlays, glide off-screen or partially clipped tiles into view before mounting with the existing crop pre-selected, and cancel active crop overlays immediately on camera zoom/glide/Focus/Overview transitions
- Preserve exact Quick Peek picture aspect ratio on wide, tall, narrow-viewport, and cropped tiles, and dismiss stale Wipe Compare, Quick Peek, Tab Drawer, Filter Lens, Page Watch, and Canvas Zone overlays cleanly across camera jumps, Focus Mode, Split Focus, Page Full, Space changes, tile concealment, and tile closing
- Block Tab Drawer on concealed tiles so hidden tab titles and URLs are never exposed, preserve in-flight loading state across window resizes, and clamp drawer width and top-safe placement on narrow or notched displays

## 1.13.3

### Better

- Smooth Space and app switching by debouncing mid-swipe unlidding past transient post-leave occlusion bounces (350 ms cooldown, 150 ms settle), deferring glass blur reactivation until Space landing, moving `NSRunningApplication.activate()` off the main thread in `bringFront`, skipping redundant `choose([])` / `raise()` / `pausedLooks()` work when refocusing the top tile, and expanding stage capture immediately for overflowing browser menus
- Reduce idle and reading CPU, GPU, and battery draw by stepping static focused tiles to 60 fps at 2.5 s and 30 fps at 8 s on battery (and 60 fps at 10 s on AC) while waking to full rate on frame 0 of input and keeping video, direct Metal scanout, recording, and PageFull smooth
- Ignore same-process popups and Chrome tab hover preview cards when they do not change the capture source or filter mode, cutting unnecessary stream wakes and 5 Hz popup polling

### Fixed

- Stop promoted floating Document PiP windows (such as Google Meet) from being adopted or resized as full-size tiles when a tab tear-off race or stale window-list snapshot reports `layer 0`, routing them to PiP instead and verifying live `layer == 0` before adopting or staging new tiles
- Keep macOS bottom-right floating screenshot preview thumbnails clickable and draggable without unfocusing the tile by pausing auto-reentry while a thumbnail is visible and exiting cleanly when the pointer moves onto it
- Stop `back()`'s Accessibility and Launch Services fallback timers from stealing focus back after you enter a tile or browser window, defer `executeHandoff` flights until Chukki lands on the active Space, and abort `whenFocused` polling immediately when focus, Space, Settings, modal, or rename state changes
- Stop tiny empty-title `AXUnknown` browser tab hover preview cards from kicking you out of a tile and being moved onto your real desktop
- Require resting stationary for 0.5 s at the top 2 pt edge before revealing the Focus Bar in Focus Mode (sweeping across top browser tabs resets the timer), and dismiss it faster (`28 pt` below, sideways below the top 4 pt rim, or `0.9 s` linger) so clicking center tabs stays clear
- Defer the top-center Command Pill for `0.45 s` (resetting on horizontal motion) when exiting a Near-Full tile across its top edge, tighten its `nearBars` margin to `12 pt` while requiring `alphaValue > 0.5`, and only reveal along the top strip when resting over the center pill so horizontal browser tabs stay clickable
- Ignore standalone macOS desktop shell overlays (Siri, Spotlight, Control Center, Notification Center, Dock, SystemUIServer) in `lookMenus()` so they never expand tile capture or shift the tile sideways via `setAside`, keep compact `AXUnknown` browser bubbles (`< 600x200`) on stage, and abort `whenFocused` polling immediately when the screen locks or sleeps
- Make the `madeClick` pairing test wait reliably on busy CI runners
- Ignore macOS persistent low-layer `Screenshot` and `Notification Centre` backdrop overlays, keep the top toolbar hidden during `Command-Shift-3/4/5` captures, keep the `Command-Shift-5` toolbar on the real display, clear stale screenshot guards on Escape, and always pair synthetic `leftMouseUp` events after `leftMouseDown`
- Accept file promises and image/document drags onto tiles with live drag previews (`wide` + `foreign`), smoother entry across Near-Full, Split Focus, and Overview, clean crossing over 2-place stage seams, exact screen-edge release, and sustained Dock/Menu Bar edge protection
- Harden detached browser tab and new window settlement with a 400 ms retry window, WindowServer title fallback, non-colliding stage slot selection, and rescue of declined popups off the hidden display
- Preserve pre-lock front state across `loginwindow` so Lock -> Lid Close -> Unlock returns cleanly to the canvas Space and restores focus, exit active tiles on lock or sleep, and restore tile scroll focus after dismissing Spotlight, Raycast, or Mission Control with Escape
- Stop off-screen lidded tiles from churning uncovered/covered during resting camera settles and skip false blurry-stream rebuilds on covered tiles

## 1.13.2

### Better

- Speed up Space-return clicks and initial scrolling by keeping live streams on `fastCaptureQueue` for in-place rate promotion, promoting clicked tiles on frame 0, collapsing redundant focus bounces, and deferring heavy Space-return IPC during active scrolling or motion
- Add consistent, accessible close buttons (`×`) to the Tabs drawer (widened to `304 pt`), New Window launcher, Scenes panel, Command Bar, Keyboard Shortcuts sheet, and Live Cutout crop overlay
- Throttle redundant cursor-shape lookups during active scrolling while the display link is already running

### Fixed

- Stop the macOS floating screenshot preview thumbnail from blocking tile clicks and screenshot drops for ~5 seconds by ignoring transparent `screencaptureui` overlay windows, latching `capWas = true` on real canvas clicks and drags, and clearing stale screenshot guards before entering a tile on drag-and-drop (including `.shared` tiles)
- Stop `endPress()` from reactivating Chukki and stealing focus back right after clicking a tile, and keep trackpad scroll gestures forwarding `.changed` and momentum phases smoothly into the focused tile (with echo filtering and unconditional end cleanup)
- Remove duplicate linked-scroll forwarding on local Split Focus scroll events
- Let two-finger pinch zoom the Overview or open canvas immediately without clicking first, while keeping Focus Mode, PageFull, Split Focus, popovers, and cursor-over-`away` tile pinches routed natively
- Keep `Control-Command-Space` (macOS Emoji and Symbols) inside browser inputs by tracking modifier+Space chord timing so releasing `Control` slightly before `Space` never misfires as `Command-Space`
- Keep Zone headers clear above member tile header strips at every zoom level (including legacy `52 pt` zones), yield Zone hit-testing to tile bodies and header strips, and align left-click and right-click with the rendered header
- Wake `.shared` tiles in place without shifting or zooming the camera
- Preserve tile focus (`away`) across involuntary `no stage`, `off the stage`, and PiP `own window` exits while the tile is still alive and non-closing
- Capture browser window handles before entering full screen on launch, harvest missing handles when visiting other Spaces, and advance remote-token scans progressively up to `150,000` so windows from long-running browser processes stay in their canvas Zones on reopen
- Verify and retry browser window focus on pointer-in entries (`goIn(..., click: false)`), assert `kAXMainAttribute` alongside `kAXRaiseAction` when raising windows, and exclude `WindowManager` and `Dock` shell overlays from click-blocking and menu checks so returning tiles respond on the first click
- Keep Near-Full tile focus when accidentally clicking the narrow decorative gutter right outside the tile edges after brushing an edge
- Confirm high-angle (`>= 85°`) lid-fall triggers with a fresh sensor read after 60 ms so gentle screen angle adjustments never tear down the hidden display or drop focus

## 1.13.1

### Added

- `Capture Screen (Real Display)` in the `Window` menu and Command Bar (`Control-Option-K`) to capture a single real display cleanly without including Chukki's hidden stage display

### Better

- Speed up initial launch wake-up by avoiding a redundant 2.6 s stage-placement wait and post-move hardware-gate stall, softening the waking veil once crisp window previews arrive, and keeping the waking pill hidden unless previews are missing or you click a waking window

### Fixed

- Keep the pointer off the hidden stage during macOS `Command-Shift-4` screenshots (including macOS 26/27 `Screenshot` overlays) and stop full-screen screenshot or system overlays from triggering false canvas menu churn
- Keep tile clicks responsive after taking or dragging a screenshot on another desktop by ignoring small high-layer screenshot thumbnails and helpers, clearing stale screenshot guards on real canvas clicks, and retrying browser activation when returning from another app
- Fix floating PiP windows disappearing during native drags by tracking pointer state while inside PiP, handing drags cleanly to MiniPlayer, re-pinning after native drags, and adopting newly spawned floating PiP windows immediately
- Stop automatic MiniPlayer/PiP from showing an unrelated foreground tab when audio plays in a background tab (including browsers with vertical tabs)
- Eliminate the resize flicker when using a 4-finger zoom-out gesture directly out of page full screen (`PageFull`)
- Keep top-row window headers clear of the centered top toolbar after Magic Fit, Fit All, and Overview (including split tiles and notched displays)

## 1.13.0

### Added

- Opt-in Canvas Apps (`Settings > General > Canvas Apps`, off by default): let selected non-browser apps join the canvas alongside browsers, and pull desktop windows onto the canvas on demand with `Pull Window Here`
- Unified Command Bar (`Control-Option-K`): instant action mode (`>`), inline `ACTIONS` results during normal search, cached symbols, keyboard-instant scope switches, and a distilled `Workbench` submenu inside the Command Pill menu
- One-tap Split-with-Last (`Control-Option-Shift-D`): pair the active window with your most recently used eligible window in a 50/50 side-by-side split, and press again to exit
- Tile-to-tile Context Drop: hold Option and drag a window strip (or drag a capture card thumbnail) onto another tile to copy a Markdown link or image file, focus the target, and paste once on explicit drop
- Live-frame Vision OCR (`Control-Option-Shift-O`, plus `Copy Text` on screenshot capture cards): recognizes text in the window directly to your clipboard without auto-pasting, with automatic CPU fallback on headless macOS VMs

### Better

- 8-frame active-motion direct Metal scanout warmup with 150 ms read-pause hold; typing exits Metal in 1 tick after a scroll
- Adaptive battery reading cadence (120 to 60 fps at 1.0x Retina), cached `Tile.app` per PID, generation-guarded async PiP drag frame reads, and lighter stage refreshes
- Pre-populate Command Bar rows and lay out its backdrop and panel inside a disabled-action transaction so opening `Control-Option-K` the first time renders cleanly on Frame 0 without flicker
- Stage the bundled optional Chrome extension outside `/Applications/Chukki.app` (`~/Library/Application Support/Chukki/extension`) with executable host script permissions so Chrome's Load Unpacked picker can select it

### Fixed

- Yield cooperative activation to Finder when revealing the extension folder, logs folder, or captures so Finder comes forward cleanly from a Full Screen canvas Space
- Fix the Chrome extension Step 3 ID field so its placeholder sits inside the input box instead of wrapping beside it
- Strip Quick Look's larger transparent shadow wrapper, clamp newly spawned overflowing Quick Look panels inside the tile, and keep `aside`/`menuPast` across screenshot exits so `Command-Shift-3/4/5` no longer shifts or slices Quick Look
- Restore the focused tile as active (`away`) when closing the Command Bar or returning to the canvas Space so scrolling stays in the tile instead of panning the canvas
- Fix `Canvas Apps` danger-text contrast polarity, cold-launch handling, browser-setting eviction guard, real sheet detection, and trailing double punctuation in the empty state
- Keep the 60 Hz battery reading loop idle at 60 Hz instead of polling repeatedly, and guard `switchBrowser`/`tabDrawer` off companion tiles
- Shift the Focus-mode camera along all four edges when a tall context menu overflows past the bottom, top, left, or right of its tile so every menu item stays visible and clickable
- Keep the focused tile active when rescuing transient external overlays (such as dictation pills, popups, or Notification Center banners) from the hidden display so scrolling stays inside the tile instead of panning the canvas
- Keep tile focus when clicking screenshot, recording, live recording badge, More, or state actions in the tile header, plus the floating Capture Card and Recording Pill, so scrolling never switches to panning the canvas
- Add an accessible `Back to canvas` button to zoomed-in tile headers and the top Focus Bar for one-click exit to overview

## 1.12.0

### Added

- Instant tooltip-proof window screenshots (`Control-Option-Shift-4`, or `Control-Option-Command-Shift-4` with VoiceOver): captures the active or hovered window directly without changing focus or dismissing open tooltips, hover states, or menus
- Zero-extra-stream window video recording (`Control-Option-Shift-5`): records hardware H.264 `.mp4` directly from the window's existing live feed with a floating recording pill (timer, Pause/Resume, Stop), Pause/Resume timestamp continuity, low-disk-space protection, and automatic finalization on close, quit, sleep, or lid shut
- Floating capture card and save location flow: saves immediately to your configured default folder (with optional clipboard copy and draggable preview thumbnail), or shows a non-blocking save popover (`Desktop`, `Downloads`, `Pictures / Chukki`, or `Choose Folder...`) with an option to remember your choice when unset
- New `Screenshots and recordings` section in `Settings > General` (and searchable via `Command-F`) for default save location, clipboard copy, `30 fps` / `60 fps` recording quality, and optional pointer overlay on screenshots
- Focus Bar camera and record buttons with live elapsed time, plus inline Focus-mode tile strip shortcuts (camera confirmation checkmark and a persistent clickable recording timer badge) and right-click / `Window` menu items

### Better

- Keep lid state stable while CoreAudio reports silence so offscreen windows stop flapping between covered and uncovered on Space switches and clicks
- Run off-space deep-sleep cache clearing once per away period instead of repeating on every Space or app switch
- Reuse procedural studio backdrop bitmaps across 1 to 2 pt window settle changes (8 pt size buckets) to avoid duplicate startup renders
- Skip Stage Manager launch activation retries behind `loginwindow` or a closed lid, and quiet no-op 0-window display-change logs
- Keep 15 to 35 fps idle animations and video off the 120 Hz display link when no input or frame backlog is present, cutting redundant frame repeats
- Pause the `1.20x` XDR headroom hold (`SteadyLight`) while on battery power so WindowServer stays on the lighter SDR path, and restore it automatically when plugged in
- Reject gentle 9 degree screen tilts at 85 degrees or wider so the lid-angle sensor stops tearing down and rebuilding the virtual display while the laptop is open
- Throttle Debug Mode system sampling and stall watchdog timers 3x on battery power (6 s / 500 ms on battery vs 2 s / 200 ms plugged in)

### Fixed

- Cancel native browser header drags inside floating Document PiP popovers (such as Google Meet) and pin the PiP window back to its stage spot so dragging inside the popover never pulls the picture off center

## 1.11.0

### Added

- Park and wake workspaces: save groups of browser windows as named workspaces and bring them back when you need them
- Quick Open bar and Paste Links (`Command-V` on the empty canvas): jump straight to tabs, windows, or pasted links without digging through menus
- Tile Tab Drawer and cleanup: view, discard, and tidy tabs for any window from one panel, including Chrome tab discarding through the companion extension
- Canvas Zones and auto-hide on screen share: group areas of your canvas with named zones that tuck away automatically when a tab shares your screen
- Live Page Cutouts: crop a live region of any page into a floating card on your canvas
- Watch for Changes: monitor a page region for visual updates and get notified when it changes
- Live Wipe Compare and Option-hover Quick Peek: compare two split windows with a draggable wipe divider, or hold Option over a tile to peek at it quickly
- Cross-browser switch in place: reopen the current page in another installed browser without losing your spot on the canvas
- Linked Scroll and Reload for splits: scroll or reload both sides of a split together
- Filter Lenses (`Control-Option-\`) and smart link opening: apply quick visual filters to the canvas and avoid opening duplicate tabs for the same link
- Dismissible first-run help pill: shows quick links to Tour, Shortcuts, and the single-card Browser Picker once launch finishes, replacing the automatic full tour on first open
- New icon-matched default theme (`Chukki`): deep night-plum studio backdrop with a warm raspberry crown, cool seafoam-mint corner glow, and crisp mint dot grid matching the app icon (8 variants, 3 editable colour wells, 0% idle CPU/GPU)
- Help popovers across all 5 Settings panes: click any `?` icon for plain-English explanations, memory guidance, dynamic shortcut hints, and a guided 3-step optional Chrome extension setup
- Full mouse and keyboard navigation across the canvas, overlays, menus, and VoiceOver controls without interfering with browser shortcuts or trackpad gestures
- Native Settings search (`Command-F`): search all 5 Settings panes and key canvas actions using plain synonyms (such as autofill, magic fit, battery, 20%, extension, or DRM), with arrow-key navigation, auto-expanding collapsed sections, scroll-to-row, and a subtle spotlight highlight
- Synced Arrange wand style picker in `Canvas > Layout and controls`: choose your default wand layout (`Fill Screen`, `Grid`, `By Profile`, `Around This Window`, or `By Last Use`) and keep it synced both ways with the toolbar wand and Arrange menu

### Changed

- Lighter defaults for new installs: Equalizer, tab counts in the switcher, sound effects, ripple, and clock default to off; Focus backdrop defaults to Dim; the idle saver runs after 60 seconds; the Arrange toolbar wand defaults to Fill Screen
- Smart Battery Saver defaults to `Auto`: keeps full speed while plugged in or above 20% battery, and slows idle background previews only at 20% or below or when macOS Low Power Mode is on (`On Battery` and `Off` remain available in Settings)
- Removed the 4 bundled photo worlds and the Citadel 3D shader to cut app size and idle graphics work while keeping themes, custom backgrounds, finishes, and grids
- Opening a new window (`Command-N`) works immediately across supported browsers, Switcher supports `Option-Return` to open in Split with stable sorting, and Split dividers show window names on hover
- Close confirmation scales more cleanly across multi-tab windows and standalone apps
- Layout snapshots survive restarts and display changes adapt live to screen resolution, scale, and refresh rate

### Better

- Zero idle compute when optional media, equalizer, clock, sound effects, and debug meter features are turned off
- Throttled glass relayouts during Now Playing spring animations and eliminated several main-thread stalls across focus, scroll, and display wake
- Focused and split windows hide overview focus borders and colored rings so reading stays clean

### Fixed

- YouTube cover images in the Now Playing bar stay centered and accurate, channel names and subscriber rows are no longer misread as track titles, and switching videos clears stale titles and artwork
- Spotify Web Player no longer triggers false floating MiniPlayer popups or shifted Daily Mix cover crops
- External link opens, web-app handoffs, Picture-in-Picture back-to-tab actions, web notifications, and Dock or Command-Tab switches now focus the right tile and tab
- Eliminated unwanted pointer jumps across window transitions, overlays, and Picture-in-Picture interactions
- Fixed a display-adaptation recursion crash and ensured deferred display updates re-run after returning from another Space
- Fixed Page Cutout opening animations to scale from the card center instead of the corner
- Paused browser windows keep their Now Playing card when the browser strips the audio suffix from the window title, and slow hidden sliders retry briefly before giving up
- Intro Floating PiP card stays clamped and clipped inside its sample box instead of dragging out or passing behind the equalizer card
- Windows recover cleanly when opening the Mac lid behind the lock screen instead of staying blurry on focus or reporting "still opening"
- Pinch-to-fill works reliably under the pointer when a window fills most of the viewport height or area, matching the interactive tour
- Selecting the Tabs filter in Go to Window loads open browser tabs on demand even when background tab indexing is turned off

## 1.10.0

### Added

- Glass behind your windows: Settings > Appearance > Finish has Sharp, Clear and Frosted, for the Desktop theme, the photo worlds and your own images. The glass stays lined up with the desktop beside the window, works in full screen, and is only as dark as the windows' names need to be read. It is one still picture, so moving and zooming cost nothing more
- See-through window: with the Desktop theme on Clear or Frosted, and Chukki as a window, the glass is real. It shows what lies behind, other apps too. Off at first: it works the graphics chip hard while a video plays or the canvas moves
- Strength and Tint: how much the glass blurs, and how much colour it has
- Confirm before closing a multi-tab window (`Settings > Canvas`, on by default): shows a glass confirmation sheet before closing any browser window with more than one tab across Chrome, Safari, Firefox, Brave, Edge and Dia. Standalone web apps and single-tab windows still close right away

### Changed

- The Glass theme is now the Desktop theme with the Frosted finish. If you used it, you have that already, with its dots
- Desktop is the last theme in the list, beside your own images

### Better

- Much lower CPU, GPU, memory and WindowServer load across live windows, video playback, desktop swipes and out-of-sight Spaces. A moving page is no longer compared picture by picture, a resting pointer no longer keeps a focused tab in fast-capture mode, background audio-only tiles cap at 30 fps, the display clock sleeps at rest, and leaving the canvas parks timers and input monitors while keeping instant recovery
- Lower idle overview GPU, CPU, and Metal memory peak: animating overview tiles capture at crisp half-scale while static tiles stay full sharpness, Metal texture wrappers drop retired window sizes immediately, and popup and display checks back off when idle
- Faster launch wake-up: shared-place windows no longer spin up extra capture streams at launch, redundant background bakes are gone, and startup waits match macOS settle times instead of stacking full hardware holds
- Instant full-screen web video with no 3-second wait screen: live video appears behind a clean black transition in about 420 ms, then settles to full edge-to-edge controls in the background
- Smoother scrolling in narrow sidebars and vertical tab strips, and full 1:1 pixel sharpness on focused windows across Retina and 4K screens
- Polished floating Picture-in-Picture controls: smooth edge and corner resizing down to compact sizes, corner-anchored dragging, Option-drag from anywhere on the frame, subtle hover corner cues, clean drag lift, and VoiceOver size actions

### Fixed

- Cursor transitions stay visible and anchored across full-screen web video, tile resizes, multi-slot stage seams, and floating Picture-in-Picture without hiding behind transparent web cursors or sticking on interrupted drags
- Floating Picture-in-Picture windows recover cleanly across Spaces and full-screen return without bouncing off-stage or leaving controls open
- Hardened Move Out and Bring Back, multi-display/notch/4K transitions, lid-close and sleep wake, Scenes, overlay clamping, and multi-browser profile window opening
- Full-screen web video from an open split, a collapsed stack or a fanned stack no longer shrinks, flashes black or drops back to the overview. Leaving full screen returns straight to your split or stack without a display swap
- Leaving Focus Mode, Near-Full, an open split, or a fanned stack returns to the zoomed or panned overview where you started instead of resetting to fit all windows, and a second tap zooms out to all windows
- Narrow split halves (such as 35/65 splits zoomed out to fit all windows) keep their title strips and bottom Split opener visible and clickable without overlapping icons or badges
- Opening Mission Control or App Exposé freezes live tiles on their last clean picture instead of shrinking or flashing blank while windows move
- Hardened WindowServer stability across multi-monitor setups, Mission Control Space drags, fast user switching, screen saver, lock screen and lid changes by removing the global event tap, coalescing display reconfiguration passes and gating every display and stream transition
- Tile corners match macOS window rounding with no white or black corner crescents in overview, near-full, split or focus mode
- Mission Control previews keep your actual canvas instead of shrinking into a small tile over a grey background
- Command-Shift-4 screenshot drags stay on your display instead of crossing onto the hidden display or resetting, and floating screenshot thumbnails no longer block pointer forwarding
- Spotlight, third-party launchers (such as Raycast and Tinycast), Upload and Save panels, Emoji Picker, Dictation, sign-in popups, Dock, Hot Corners, Universal Control, Bluetooth Magic Trackpad swipes and off-Space shortcuts stay responsive alongside Chukki
- The Stack, Split and Swap drop bar stays aligned with the target tile near screen edges
- On a screen that is not Retina, such as a 4K screen at its full resolution, the icons over a window are no longer twice as big
- A window in focus, near full or in an open split fills a screen that is larger than your MacBook's. It stayed at the MacBook's size, 45% of the width of a 4K screen
- A window in view fills the canvas again when you move that to another screen or make it full screen
- Chukki starts in full screen also when you open it from another app's full screen. macOS refused it there, and Chukki stayed a window

## 1.9.2

### Fixed

- A click goes into a video that is in full screen. After a click on the page's own full-screen button, the window said "That window is still opening" to every click until the full screen ended
- A swipe between desktops no longer stops for a second or more about a minute after a video's full screen. The hidden display gets its full width back when nobody has touched the Mac for 10 seconds, not under your hand
- A split you ask for right after a video's full screen says that the second live window is coming, and it comes in a few seconds. It said to change a setting that was right already, and waited a minute
- An external screen keeps its resolution while Chukki is open. macOS could switch a 4K screen to a scaled mode with three times the pixels each time Chukki's hidden display came, and back when it went
- With Stage Manager on, the tiles no longer show small, slanted pictures of their windows for the first seconds after a start
- A small picture of a window is no longer slanted at some window widths

## 1.9.1

### Better

- The pointer stays smooth in a window while another app's panel is on your screen, also on a busy Mac. After a screenshot, for example, the screenshot tool leaves one over the whole screen, and every move of the pointer waited for an answer from macOS
- Chukki does less work for a window that stands still while the pointer rests in it

### Fixed

- A split opens at its full height the first time after a start. Its two windows came back a little too short, and grew a moment after the split had opened
- Closing the lid with another screen attached could stop macOS's window server. Chukki now rests while the lid is shut: your browser windows show on the other screen as plain windows, and go back to their places when you open the lid
- A lid lowered slowly is seen in time too. It was noticed only as it shut, too late to take the hidden display away
- No "Windows stopped updating" message for the time the lid was shut while the Mac stayed awake

## 1.9.0

### New

- Hide a window in an open split: the bar on the line between the two has an eye at each end, for the window on that side. Click it again to show the window
- Take Out of Stack, in the menu of a card and in Arrange: it goes beside its stack, the others stay
- Whole Stack, in the same menu (Both Windows for a split): hide, copy links, move out or close all of them at once

### Better

- Swap Sides (Control-Option-X) works on a split on the canvas too, not only on an open one, and you can undo it
- A split's menu has one Open Split, and Separate takes it apart
- Every button on the bar of an open split says what it does
- The eye stays on a half of a split when it is small

### Fixed

- With the bar of an open split out, a click in the page above or below it goes to the page
- A window that waits for its turn to be live is sharp again soon after it changes size, for example when a split joins a stack or a card comes out of one. It stayed blurry for up to half a minute

## 1.8.1

### New

- Split two windows and they stay together: hold a window over another and choose Stack, Split or Swap. A split moves and arranges as one, and opens side by side on the whole screen with a tap. Unstack takes it apart
- Hide Contents (Control-Option-H, the eye on a window's title, or its menu): frosted glass over one window, alone, in a stack or in a split. Its title goes too, no click or key gets in, and it stays hidden after a restart. For a shared screen or a call
- While your windows come back at launch, each one that is not live yet has a light on its bottom edge, and a line at the foot of the canvas counts the ones that are
- Drag a browser window by its own header to move it on the canvas
- Debug Mode (Settings > General, off by default): records late frames, swipes, how soon a key press shows, and what your Mac was doing, so that a slow moment can be explained. The files stay on your Mac for 7 days, 1 GB at most, and never hold a page title, a web address or which key you pressed

### Better

- Letters show one frame sooner in pages that fade them in, and right after you scroll
- Command-Tab or a click in the Dock to a browser brings you back to the canvas when its windows are there. On macOS 27 nothing happened
- A launcher such as Tinycast, Raycast or Alfred on Command-Space opens on your screen while you work in a window. Before, it opened where you could not see it
- The bar on the line between two split windows goes away by itself
- Settings are in the order you need them: Open at login is at the top of General, and the setting for protected video is out in the open under Canvas
- The mark of a window that is out on your desktop has a cross, to leave the window there for good
- Protected video that comes out blank is noticed too, not only black video, and Chukki offers to show it on your desktop

### Fixed

- A window, a stack or a split held over a split now offers Stack and Swap. Swap puts your window in the place of the half under your hand. A split you hold, and a card or a half you pull out, offer the choices too
- Chukki no longer ends by itself just after the Mac wakes, when macOS sends an empty picture of a window
- After you open the lid and unlock, your browser windows no longer lie on the desktop for some seconds
- Fewer dropped frames for the seconds after you swipe to the canvas on an XDR screen, while macOS fades the brightness
- A window you hid stays hidden when you close and open it again, or when its browser starts again
- The playing bar no longer shows the title of a page you hid. It still names the song
- A quit right after a new hidden display waits for macOS to finish that change
- A window's picture is never stretched, and never another window's, while windows trade places
- A private Safari window says that it is private once, not twice
- Without Debug Mode the log holds only what is needed to explain a problem

## 1.7.0

### Your Mac stays safe and smooth

- Closing the lid with Chukki open could freeze the whole Mac. On MacBooks with a lid angle sensor, the hidden display that macOS got stuck on now goes while the lid is still closing. You come back to the canvas, and your windows are live again about 3 seconds after you open the lid
- Swipes between desktops lose far fewer frames (about 2% late, over 5% before), because your live windows share one hidden display
- Swipes in and out of the canvas no longer start a brightness fade on XDR screens, and no window is covered or slowed down before a swipe has ended
- Zooms are smoother and sharper: windows keep their detail when they are small, the window you go into is at full resolution from the first frame, and nothing is stretched
- Less memory: photo backgrounds, window covers and saved pictures take a fraction of what they did
- Under heavy load, Chukki slows down the windows you are not using, not the one you are in

### New

- Swap two windows: drag one over another and choose Stack or Swap. Hold Command to let it lie on top. Also in a window's menu and in Arrange
- Your Images: up to 50 pictures of your own as backgrounds
- New theme "Desktop": your Mac's own wallpaper behind your windows. There are 18 themes now; the 7 that looked soft are gone
- New windows and torn-off tabs go straight to the canvas. Sign-in windows stay on your desktop

### Better

- At launch each window's own picture is there within a moment, in place of a grey card
- What you type right after you zoom into a window arrives in that window
- The playing bar shows Spotify and other players as soon as they play. A notification sound, a mailbox or a chat no longer shows as music
- Spotlight by a pinch, and another app's popover such as dictation, open where you can see them while you work in a window
- Settings, Report Issue, the tour and the first-run card have clearer texts, readable buttons and one shape for all of them. Each icon has one meaning
- A right-click menu near the edge of a window shows in full
- A video grows from its place in the page to the full screen, and goes back the same way, with no stretched picture. The first one takes about 3 seconds and shows how far it is. While it plays, your other windows pause
- A click on a window that is still on its way takes you in as soon as it is there

### Fixed

- No grey box when you come back to the canvas after a while, and no white strip beside a window that just changed its size
- Quit while you work in a window, and the next start shows all your windows at once. Before, the canvas stayed empty for about 5 seconds
- A video that only starts on black no longer brings the message about protected video
- Started behind the lock screen, Chukki waits for you to unlock and finds all your windows
- A quit just after a screen changed its size puts every window back in its right place
- A browser that you turned off in Settings stays off for its web apps too
- An invisible browser that a script starts no longer appears as a grey window
- Private names stay out of the log, and out of a report once Redact is on
- Updates keep the Screen Recording and Accessibility permissions when files were removed from the app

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
