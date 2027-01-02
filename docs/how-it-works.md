# How Chukki works

## From Chrome to the canvas

1. `HiddenDisplay.swift` makes a hidden display with Apple's private `CGVirtualDisplay` classes, declared in `Sources/vd.h`.
2. Each Chrome window moves to its own place on that display through Accessibility. Chrome draws it at full rate, as on any screen.
3. ScreenCaptureKit delivers a live picture of each window. The canvas shows it as a tile.
4. When the pointer enters a tile, the real pointer jumps to the same point of the real window. Chrome handles everything from there. Chukki draws a pointer of its own on the canvas so that you see where you are.

Chukki doesn't patch Chrome, require an extension (an optional companion bridge lives in `extension/`), tap events or read Chrome's data folder. It turns Stage Manager off at launch, because Stage Manager takes windows off the hidden display, and turns it on again at quit.

## Source map

| Area | Files in `Sources/` |
| --- | --- |
| Launch, menus, hot keys, quit | `main`, `AppDelegate`, `Support`, `SystemHooks`, `Quit` |
| Canvas, camera, input | `CanvasView` and its `+` files, `Geometry`, `Hand` |
| Live pictures, hidden display, browsers | `Tile`, `Presenter`, `HiddenDisplay`, `Lid`, `ChromeAX`, `BrowserAdapter`, `Saver` |
| Look, worlds, copy, sound | `Tokens`, `Themes`, `Backgrounds`, `TileChrome`, `Copy`, `SoundFX` |
| Arranging | `Guides`, `Layouts`, `Stacks`, `Sizes`, `Picks`, `Lock`, `SmartRules`, `Conceal` |
| Getting around | `Switcher`, `FocusMode`, `SplitFocus`, `ZenMode`, `PageFull`, `MoveOut`, `Links`, `Scenes` |
| Music and video | `PlayBar`, `Song`, `MediaCoordinator`, `Equalizer`, `MusicPane`, `MiniPlayer`, `VideoPart`, `Pip` |
| Other interface | `Shelf`, `Clock`, `Settings`, `SettingsDispatch`, `SettingsWindow`, `ShortcutSheet`, `Onboarding`, `NewWindowPopover`, `Loader`, `LaunchPill`, `AppStates`, `Toast` |
| Measuring | `Perf` (Debug Mode), `Energy`, `Meter` |
| Checks | `SelfCheck`, and `WebTest`, `E2E` and `Meter` in test builds |

## Rules that came from measurements

Breaking one of these costs frames or stability, so measure before you change them.

- Don't change a capture stream while the view moves. Each change stretches 3 to 6 frames, so `fly.near` waits until landing +1 frame.
- While the view moves, only set the position, transform and opacity of layers that already exist. `Backgrounds.applyParallax` updates pre-baked plane matrices only, and `bgParallax` changes route straight to `layoutDepth()` without re-baking bitmaps.
- Keep `Tile` frame comparison on the 64-band full-point-density digest (2 KB per tile; `look` in `Tile.swift` says when it reads less) instead of retaining a second `IOSurface`, and downsample `.shared` snapshots immediately when a tile leaves live slots.
- Keep `Tile.pool` at 8 pictures for a stream at the display's rate. The queue, the Presenter and the screen can hold 5 at once, and macOS drops a frame without a word when none is free.
- Keep one anchor capture stream alive in place at 1 frame per 60 s (`offSpaceSlow`) under opaque lids while out of sight instead of stopping every stream, serialize brand-new `SCStream.startCapture()` calls on `Tile.startQueue`, and defer `0 -> 1` stream starts until `DisplayGate.isQuiet()` and 0.5 s past Space switches (`0.3 s` for `1 -> N` secondary starts). Dropping active streams to zero tears down macOS's menu-bar screen-sharing Live Activity and rebuilding it mid-Space or display change can deadlock WindowServer's menu-bar rebuild against Core Animation's fence batches.
- A split's seam moves without a change of a stream: at the press both halves' pictures get room for the widest half (`Tile.room`), and the windows change size inside it. Only the picture knows which size the browser has drawn, so its width is read from the picture (`drawnWidth`, 12 pixels). The seam moves on every frame, a heavy page draws 25 to 60 new sizes a second, so they are not tied to each other: the browser whose half grows is asked for the place your hand will have reached when the picture comes (`SeamLead`), or for its last width at once when the seam moves by itself, and the other one for the width of now (`followSeam`). The seam goes no further than both pictures reach (`SeamJoin.reach`, `drawSeam`). The right half's picture is cut at its left (`halfPart`), so both pages lie still at the sides of the screen. A page gets a new size once it has drawn the one before the last (`SeamPace`): one that gets them faster starts over each time, and draws nothing until your hand rests. A tile's layer has no action for its picture or its cut (`Tile.init`): the system's own fade of 0.25 s showed the old picture stretched into the new cut.
- A saved picture for the way into focus (`TileSnap`) has every pixel of the window or is not used. A smaller one is a blur until the live picture comes.
- Trilinear filtering makes smaller copies of each new picture. On a live window that cost 2 ms of the GPU a frame, so `Tile.pickFilter` uses it only below 60% of the picture's size, where it shows.
- Take no screenshot and open no window during a swipe between desktops (`Tokens.awayWait`, `wallDue`). One screen-sized screenshot held up the window server for 80 to 170 ms.
- Leave a window uncovered for 3 seconds after its size changes (`painted`). Chrome stops painting when it is covered, and half of the page stayed white.
- macOS sends no notice for `kAudioProcessPropertyIsRunningOutput`. `SoundWatch` listens to the process's running state and devices, which change within 5 ms.
- Don't throttle live visible 120 Hz streams to 4 Hz or walk `AXWebArea` / call `askOpen` on quiet multi-tab Chromium windows.
- Cap `lidPool` to `max(1, places.count)` at rest and retire spare virtual displays safely 3 s apart via `DisplayGate`.
- Spread each scroll event over the frames until the next one (`steer`): 2 at 60 events a second. Decide that by the time between events alone; "is the last step over" is always yes, and the view stood still in every second frame.
- Don't answer late frames with fewer pictures. Each step down and up changes streams, which makes the next late frame. `SystemPressure` listens to memory and heat only.
- App Nap stays off to the end (`AppDelegate.awake`), also out of sight: the lid watch is a timer, and a late one leaves the hidden display behind a shut lid.
- Metal shows a moving page without a lost picture but costs a frame (31 ms from the page to the glass, 22 as a layer's contents). Typing is one or two pictures a key, or up to 26 where a page fades each letter in, so `direct` takes Metal only for 30 close pictures in a row and gives it back after a second under 20.
- While you type, under 60 pictures a second end Metal.
- macOS sends 120 "screens changed" notices a second while an XDR screen fades its brightness (2 to 3 s at each way in from a desktop at plain white). Don't work on each: `NoticeBurst`.
- `CGEventSource` tells ages and counts of keys, clicks and scrolls half a second late on macOS 27. Never time a key with them: `LastHand` and Debug Mode's key listener have the event's own time.
- Command-Space may belong to another launcher (Tinycast, Raycast, Alfred). It opens under the pointer, on the hidden display, before this app sees the key, and it keeps that place when moved. `launcherHere` takes the pointer out and presses the key twice more: closed there, opened here. Don't bring this app to the front for it: macOS's Spotlight needs that, another launcher does not.
- A see-through window (`layGlass`) costs nothing while nothing on it moves. While the canvas moves, the graphics chip was 35% busy against 0% for an opaque window with a picture, in a test window of 1420x900 at 120 Hz; the window server's CPU was the same, and so was the cost at a radius of 12 or 48. So never blur in the app itself, and don't animate anything on it at rest.
- The display link sleeps at rest. Anything that `tick` moves must call `wake()` when it starts.
- Don't call another process from the main thread on every pass.
- A drag of the browser's header becomes a tile drag (`followFrame`, `grabHeader`, `carry`). Chukki sends the browser a mouse-up first, because a window that still follows the pointer would come along to your screen. From then on macOS says that no button is down, so ask `dragHeld`, not `NSEvent.pressedMouseButtons`, whether a tile drag goes on.
- ScreenCaptureKit doesn't retain `backgroundColor`. Use `CGColor.clear`, never a temporary colour.
- One hidden display for all live windows (`stageCut`). Each display more costs frames in every swipe between desktops, whatever is on it. It gets narrow under a page's full screen (`narrowStage`) and never grows: the grown part gives no pictures, so a new one takes over (`setLive`), a minute later and only on a Mac that nobody has touched for 10 s (`maySwapStage`): the two display changes hold every screen for a moment.
- The hidden display goes before the lid is shut (`Lid.swift`). Left alone behind a shut lid, macOS makes it the main display, and the window server hung in that change in 3 of 22 lid closes. Without it a lid close changes no display at all. A lid lowered slowly has no speed to see, so between 55 and 40 degrees a drop of 3 degrees in 1.5 s counts as falling too (`LidFall`), and no display is made below 50 degrees.
- No hidden display is made behind a shut lid, with another screen on either (`makeStage`, `mayComeBack`). macOS made one that came there the main display, with the canvas on it, and pulling that screen's cable leaves it alone behind the lid. The browsers show on the other screen until the lid opens (`lidRest`).
- Your screens keep their modes (`keepScreenModes`). macOS saves an arrangement for each set of displays, and the set with the hidden display in it can hold an old mode for another screen: a 4K screen went from 3840x2160 to 6720x3780 pixels each time the hidden display with that number came. The mode from before is set back, with every screen at its place of before, and saved, once for each set (each number a hidden display can have is a set of its own). The hidden display is known there by its number and never held: an object kept in a waiting closure keeps the display on after a falling lid has let go of it. A mode chosen for a screen while Chukki is open is undone the next time: choose it with Chukki closed.
- Without HiDPI (a 4K screen at its native scale) macOS starts a hidden display in a mode of its own choice, not in the one it was made for. `placeDisplays` sets it in the same change that moves the display to its corner.
- macOS keeps an arrangement for each set of displays and puts it back when one goes. After a swap of the hidden display that can move the new one away from its corner. The next display change must wait 2.6 s, so the windows go along at once (`layoutStage`, `along`), and the move back is kept in macOS, so it does not happen again for that set.
- Remove the hidden display rarely and at rest. See [Hidden displays can freeze the Mac](development.md#hidden-displays-can-freeze-the-mac).
- `SettingsDispatch.swift` is the single owner for canvas setting notifications; `AppDelegate.swift` handles app-level keys (`fullScreen`, `hotKeyMods`, `extensionBridge`).
- At launch the windows become tiles once the hidden display has its place (about 3 s: `DisplayGate` keeps its 2.6 s quiet time after the full screen change). Until then each saved tile shows one screenshot of its window (`sneakPictures`). With Stage Manager on at the start, a window is a thumbnail in perspective for a moment after Chukki turns it off: its screenshot waits until the window is drawn at its own size (`drawnSmall`). Live pictures of a window at its desktop size were tried and looked stretched.
- The 12 built-in themes draw lightweight gradients, meshes, textures, halftone, solid Void, or the user's Desktop picture. `CustomWallStore` manages up to 50 user images with 304x202 swatch thumbnails, Rec.709 polarity detection, and `.bak` recovery.

## Pressing a player's buttons

The music bar presses the buttons of the page itself, through Accessibility. The code is in `Song.swift`.

- Chromium only lets a page's button be pressed while `AXEnhancedUserInterface` is set on the app. It takes 2 seconds to start. Before that a press reports success and does nothing. Chukki sets it when it finds a player it can't press, and clears it when it quits.
- The value is set on, on, then off. Chromium counts the requests and opens; macOS keeps the last value. If it stayed on, macOS would animate every window move in Chrome, and a resize right after a move would cancel the move.
- A covered page does what you press but doesn't report it. `AXScrollToVisible` makes it report within about 20 ms, without moving anything.
- A page that was covered before the first question shows nothing until it has been drawn once.
- The Mac's media key goes to whatever played last and can't be aimed. Chukki uses it only for a single player without a button in reach, such as a tab behind another one.

## Why some parts are made by hand

Capture, hot keys, share, undo, settings, glass, haptics, VoiceOver and opening at login use the standard macOS interfaces. These have no public interface that does the job:

| Feature | Reason |
| --- | --- |
| What plays, stop and play | macOS 15.4 closed the system's list of players to other apps. Chukki pairs CoreAudio per-process audio output detection with Accessibility controls. |
| Hidden display | `CGVirtualDisplay` is private. |
| The pointer over a tile | Its speed and shape aren't available. `NSCursor.currentSystem` is deprecated; if macOS stops answering, the log says so once. |
| Window numbers and the four-finger tap | Both need private calls. |
| See-through glass | The public blur behind a window has fixed strengths. `CGSSetWindowBackgroundBlurRadius` takes a radius; iTerm2 and other terminals use it. It is looked up at launch, and without it the still picture stays. |
