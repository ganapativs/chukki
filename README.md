<p align="center">
  <img src="assets/logo/chukki-256.png" width="128" alt="Chukki icon">
</p>

<h1 align="center">Chukki</h1>

<p align="center">All your browser windows, live, on one infinite canvas.</p>

<p align="center"><a href="https://ganapativs.github.io/chukki">ganapativs.github.io/chukki</a></p>

<p align="center">
  <a href="https://github.com/ganapativs/chukki/releases/latest"><img src="https://img.shields.io/github/v/release/ganapativs/chukki?color=D81B60" alt="Latest release"></a>
  <a href="https://github.com/ganapativs/chukki/actions/workflows/release.yml"><img src="https://github.com/ganapativs/chukki/actions/workflows/release.yml/badge.svg" alt="Build status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="MIT license"></a>
</p>

<p align="center">
  <img src="assets/screenshots/tour.gif" width="960" alt="Chrome, Firefox, Brave, Edge and Safari windows on one canvas: going into one with a four-finger tap, then moving, resizing and stacking them, putting two side by side in a split, hiding one, opening the launcher, and changing the world behind them">
</p>

Chukki is a Mac app for people who keep a lot of browser windows open. It lays out Google Chrome, Safari, Safari Technology Preview, Firefox, Brave, Microsoft Edge, and Dia on one canvas you can pan and zoom. Every window stays live, and you can click, type and scroll in any of them right there.

**Uses your existing browsers.** Chukki works directly with the browsers you already have installed and open: Google Chrome, Safari, Safari Technology Preview, Firefox, Brave, Microsoft Edge, and Dia. It doesn't bundle a separate Chromium browser or ask you to set anything up again. Your profiles, logins, bookmarks, cookies, and extensions stay right where they are.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/ganapativs/chukki/main/install.sh | sh
```

The script downloads the latest release, checks it and copies it to your Applications folder.

You can also download `Chukki.dmg` from the [latest release](https://github.com/ganapativs/chukki/releases/latest) and drag the app to Applications. macOS will stop the first launch, because the app is not notarized by Apple. Go to System Settings > Privacy & Security and click Open Anyway. You only do this once.

You need macOS 14 or later and a supported browser. Menus are matched by Accessibility role and action across macOS locales instead of English menu text alone.

## Permissions

Chukki asks for two permissions when you first open it.

| Permission | What it is for |
| --- | --- |
| Screen Recording | Showing your windows live. The equalizer also uses it to hear browser sound. |
| Accessibility | Moving browser windows, and passing your clicks and keys to them. |

No telemetry. Chukki has no account, collects no data, and never sends anything about you or your windows.

## Updates

Once a day Chukki asks GitHub whether there is a newer release. That is its only network request, and you can turn it off in Settings > General. When there is one, click Update: Chukki closes, updates and opens again in about 20 seconds.

You don't repeat the security steps. macOS keeps the two permissions, because every release is signed with the same certificate, and Chukki won't install a download that isn't.

## Using it

Put four fingers on the trackpad and tap: the window under the pointer fills the view. Tap again to see them all. Pinch to zoom, scroll to pan, and click a window to work in it.

![Reading a Wikipedia page inside a window on the canvas](assets/screenshots/window.png)

The other keys worth learning first:

| Keys | What they do |
| --- | --- |
| <kbd>Option</kbd> <kbd>Tab</kbd> | Show all windows, or go into the one under the pointer |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>K</kbd> | Search windows and tabs (`All`, `Windows`, or `Tabs`) |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>J</kbd> | Open Scenes to save and restore canvas snapshots |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>D</kbd> | Make a split of two windows and open it, or go out of it |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>X</kbd> | Swap the sides of a split |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>1</kbd> to <kbd>9</kbd> | Jump to a window |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>G</kbd> | Arrange everything in a grid |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>L</kbd> | Lock pan, zoom, or arrange independently |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Z</kbd> | Zen Mode: fold the toolbar, map and playing bar into one pill |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>H</kbd> | Hide a window's contents behind frosted glass, and show them again |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Return</kbd> | Focus: one window, edge to edge |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>/</kbd> | Show [every shortcut](assets/screenshots/shortcuts.png) |

Hold one window over another and three choices show on it: Stack, Split and Swap. Stack piles them up, Split keeps the two side by side, and Swap trades their places and sizes. Open a stack and it lays its windows out for you.

![A window held over another, with the choices Stack, Split and Swap on it](assets/screenshots/drop.png)

![An open stack with three windows](assets/screenshots/stack.png)

## Built for deep work

- **Zen Mode (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>Z</kbd>):** folds the toolbar, map, and playing bar into one quiet capsule. Click it to bring everything back.
- **Always-Live windows:** pin up to `liveWindows - 1` windows from the title bar so a video or dashboard never pauses when you work elsewhere.
- **Hide Contents (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>H</kbd>, or the eye on a window's title):** frosted glass over one window, for a shared screen or a call. Its title is hidden too, no click or key gets in, and it stays hidden after a restart.
- **Split lock controls (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>L</kbd>):** lock pan, zoom, and arrange independently. Lock the canvas at your preferred scale and still use a four-finger tap to jump into any window.
- **Zero-flicker Focus Mode:** transitions directly between mobile/tablet and desktop sizes without flashing the wrong layout. The Command Pill defaults to top-center (or Left in `Settings > Canvas > Toolbar position`), the Focus Bar reveals along the top edge after `0.20 s`, and the bottom edge stays open for the macOS Dock.

![Six windows on the canvas, one of them hidden behind frosted glass](assets/screenshots/hide.png)

![Zen Mode folding the chrome away over six live windows from five browsers](assets/screenshots/zen.png)

![The canvas with the centered toolbar and a docked stack of three windows](assets/screenshots/controls.png)

## Workspaces, tabs, and splits

- **Tab-scoped switcher (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>K</kbd>):** filter between `All`, `Windows`, and `Tabs` (`Tab` cycles, `⌘1`–`⌘3` jump) with distinct rows and lazy Accessibility tab indexing so you jump straight into the exact tab.
- **Scenes (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>J</kbd>):** save and restore named layouts, stacks, colours, and Always-Live pins in `scenes.json`. Reboot-resilient fingerprint matching survives `CGWindowID` resets across browser restarts, with inline Save/Update/Delete and Undo.
- **Split (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>D</kbd>, swap <kbd>Control</kbd> <kbd>Option</kbd> <kbd>X</kbd>):** hold a window over another and pick Split. The two stay together on the canvas and open side by side on the whole screen, with a seam that snaps between `50/50`, `65/35` and `35/65`. An eye at each end of the bar on the seam hides the window on that side. Separate takes them apart. It needs two Live Windows.
- **Smart rules & domain auto-stacking:** opt-in `Settings > Canvas` toggles (`autoStackMedia`, `autoStackDomain`, `autoColorProfile`, all off by default), custom rules in `rules.json`, and `Arrange > Apply Smart Rules`.
- **Per-browser selector:** `Settings > Canvas > Installed browsers` lets you toggle each installed browser (Google Chrome, Safari, Safari Technology Preview, Firefox, Brave, Microsoft Edge, and Dia) individually with live running indicators and an active count pill, while rescuing any hidden-display windows if a browser is turned off.
- **Multi-browser `+` launcher:** click `+` to open a floating glass launcher with a browser strip and running indicators, per-browser profiles (with quiet one-click Private pills on multi-profile browsers and explicit Normal/Private rows otherwise), a Web Apps grid, and live search across browsers, profiles, private modes, and apps (`←`/`→` switches browsers, `⌘1`–`⌘7` jump, `⌥↵` opens in Private).
- **Opt-in local extension bridge:** off by default (`extensionBridge`). Connects to the bundled MV3 companion ([extension/README.md](extension/README.md)) over an owner-only POSIX Unix socket (`0600`, zero network exposure).

![The + launcher with Chrome, Safari, Safari Technology Preview, Firefox, Brave, Edge and Dia, over windows from several browsers](assets/screenshots/launcher.png)

![Tab-scoped Spotlight switcher searching both windows and individual tabs](assets/screenshots/switcher-tabs.png)

![Scenes modal with saved workspace snapshots and procedural mini-maps](assets/screenshots/scenes.png)

![A split with a Chrome window and a Safari window side by side](assets/screenshots/split-focus.png)

Some other things it does:

- Arranges windows by grid, browser profile, last use, or around the one you are in.
- Detects playing audio per process over CoreAudio, pulls crisp Retina covers, and drives playback across Chrome, Safari, Firefox, Brave, Edge, Dia, Music, and Spotify without stealing scroll focus on track changes, plus an equalizer in [eight looks](assets/screenshots/equalizer.png).
- Keeps a playing video in the corner when you move away from it.
- Moves a window out to your desktop, and back in: click its mark on the canvas, right-click Chukki in the Dock, or press <kbd>Control</kbd> <kbd>Option</kbd> <kbd>B</kbd> in the window. Shows a one-click Rescue toast when protected video goes black, with an opt-in auto-rescue setting in `Settings > Canvas`.
- Records what was slow when you turn on Debug Mode in `Settings > General`. The files stay on your Mac.
- Defaults haptic feedback to Snaps only, adds short acoustic cues timed to your actions, and includes a 5-chapter interactive tour (`Help > Interactive Tour…`).
- Comes with 17 worlds to put behind your windows, one of them your own Mac desktop picture, and takes up to 50 images of your own. Pictures can be sharp, clear glass or frosted glass, as strong as you like, and with your own desktop the glass is see-through.
- Takes its hidden display away while you close the lid, on MacBooks with a lid angle sensor, and has it back about 3 seconds after you open it.

<p align="center">
  <img src="assets/screenshots/themes.png" width="560" alt="The world picker in Settings, showing all 17 worlds and a place to add your own images">
</p>

## How it works

1. Chukki creates a display that you can't see, and moves your browser windows onto it. Each browser thinks they are on a normal screen, so it keeps drawing them.
2. macOS's ScreenCaptureKit sends a live picture of each window, and the canvas shows those pictures as tiles.
3. When you go into a tile, your pointer moves to the same spot in the real window. Hover, clicks, scrolling and typing are then handled by the browser itself.
4. When you quit, the windows go back to where they were.

All 7 supported browsers (Chrome, Safari, Safari Technology Preview, Firefox, Brave, Microsoft Edge, and Dia) are enabled by default. You can turn individual browsers off in Settings. By default there is no extension and no change to your browsers, and Chukki never reads their files. An optional local-only native messaging bridge ([extension/README.md](extension/README.md)) uses an owner-only Unix socket (`0600`) when turned on in Settings. The hidden display uses a private macOS interface (`CGVirtualDisplay`), because there is no public one. [How it works](docs/how-it-works.md) has the details.

## Performance

Measured on one Apple silicon MacBook with a 120 Hz display. Expect other numbers on your Mac.

| What | Measured |
| --- | --- |
| From launch until the hidden display is ready | about 5 seconds |
| Quit | off your screen in under a second, then about 6 seconds in the background |
| First full-screen video | about 3 seconds to open |

Your live windows share one hidden display, which keeps swipes between desktops smooth. That display costs memory. It belongs to macOS's WindowServer process, so you won't see it next to Chukki in Activity Monitor. In Settings > Canvas you can choose how many windows stay live. The others get a new picture every 15 to 60 seconds.

## Limitations

- Hardware-protected video (FairPlay and Widevine, such as Netflix) can render black on the hidden display. Chukki shows a one-click Rescue toast to move the window out to your main screen, or you can enable auto-rescue in Settings > Canvas.
- macOS 15.4 and later restrict the system `NowPlaying` list to other apps, so Chukki uses CoreAudio per-process detection and Accessibility media controls instead.
- Safari locked Private Browsing shows the macOS Touch ID or password unlock sheet. Chukki steps back for the unlock prompt and returns to the window once unlocked.
- Dia leaves "Incognito" out of its window title. Chukki detects Dia Private windows opened from its launcher as well as pre-existing Private windows using Accessibility markers.
- Tab indexing works across Chromium, WebKit, and Gecko browsers, though deep Accessibility tab trees still vary by browser version.
- Stage Manager is turned off while Chukki runs and restored when you quit.
- Intel Macs get a build, but nobody has tested it on one.
- While a video plays in full screen, the other windows on the canvas pause.
- After you quit, Chukki takes about 6 seconds in the background to remove its hidden display. Let it finish rather than force quitting, because macOS can end your session when a display vanishes in the middle of another change.

## Build it yourself

You need the Xcode 27 command line tools. There are no packages to install.

```sh
git clone https://github.com/ganapativs/chukki.git
cd chukki
scripts/build.sh
open Chukki.app
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers how to make a change, and [docs/development.md](docs/development.md) has the test commands.

## Why Chukki?

Chukki means dot in Kannada and Telugu. The name follows the core gesture:

- **Four-finger tap:** how you zoom into a window and back out.
- **The icon:** four dots, one for each fingertip.
- **The name:** the dot is in both the icon and the name: short, easy to say, and distinct.

## License

[MIT](LICENSE). Chukki is not affiliated with Google, Apple, Mozilla, Brave, Microsoft, or The Browser Company.
