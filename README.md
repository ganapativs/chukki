<p align="center">
  <img src="assets/logo/chukki-256.png" width="128" alt="Chukki icon">
</p>

<h1 align="center">Chukki</h1>

<p align="center">All your browser windows on one big canvas.</p>

<p align="center"><a href="https://ganapativs.github.io/chukki">ganapativs.github.io/chukki</a></p>

<p align="center">
  <a href="https://github.com/ganapativs/chukki/releases/latest"><img src="https://img.shields.io/github/v/release/ganapativs/chukki?color=D81B60" alt="Latest release"></a>
  <a href="https://github.com/ganapativs/chukki/actions/workflows/release.yml"><img src="https://github.com/ganapativs/chukki/actions/workflows/release.yml/badge.svg" alt="Build status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="MIT license"></a>
</p>

<p align="center">
  <img src="assets/screenshots/tour.gif" width="960" alt="Chrome, Firefox, Brave, Edge and Safari windows on one canvas. Someone goes into one with a four-finger tap, moves, resizes and stacks a few, puts two side by side, hides one, finds a window by typing, takes a screenshot and opens the launcher">
</p>

Chukki is a free Mac app for people who keep a lot of browser windows open. It lays them out on one canvas that you can pan and zoom. Every window is the real one, so you can click, type and scroll in it right there.

It works with the browsers you already have: Chrome, Safari, Safari Technology Preview, Firefox, Brave, Edge and Dia. Your logins, profiles, bookmarks and extensions stay as they are.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/ganapativs/chukki/main/install.sh | sh
```

The script downloads the latest release, checks it and copies it to your Applications folder.

You can also download `Chukki.dmg` from the [latest release](https://github.com/ganapativs/chukki/releases/latest) and drag the app to Applications. macOS will stop the first launch, because Apple has not notarized the app. Go to System Settings > Privacy & Security and click Open Anyway. You only do this once.

You need macOS 14 or later.

### Permissions

Chukki asks for two permissions when you first open it.

| Permission | What it is for |
| --- | --- |
| Screen Recording | Showing your windows, taking screenshots and recordings of them, and hearing browser sound for the equalizer |
| Accessibility | Moving browser windows, and passing your clicks and keys to them |

There is no account and no telemetry. Once a day Chukki asks GitHub whether there is a newer release. That check and the update itself are the only things it uses the network for, and you can turn the check off in Settings > General.

When there is a new release, click Update. Chukki closes, updates and opens again in about 20 seconds, and macOS keeps the two permissions.

## Using it

Put four fingers on the trackpad and tap. The window under the pointer fills the view. Tap again to see them all. Pinch to zoom, scroll to pan, and click a window to work in it.

![A Wikipedia page open in a window on the canvas](assets/screenshots/window.webp)

These keys are worth learning first:

| Keys | What they do |
| --- | --- |
| <kbd>Option</kbd> <kbd>Tab</kbd> | Show all windows, or go into the one under the pointer |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>K</kbd> | Open the Command Bar |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>1</kbd> to <kbd>9</kbd> | Jump to a window |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>R</kbd> | Arrange your windows to fill the screen |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>D</kbd> | Put two windows side by side, or go back |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Return</kbd> | Focus on one window, edge to edge |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>H</kbd> | Hide a window's contents, and show them again |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Shift</kbd> <kbd>4</kbd> | Take a screenshot of a window |
| <kbd>Control</kbd> <kbd>Option</kbd> <kbd>/</kbd> | Show [every shortcut](assets/screenshots/shortcuts.webp) |

Help > Interactive Tour takes you through the rest.

### Keep windows together

Hold one window over another and three choices come up. Stack piles them up, Split keeps the two side by side, and Swap trades their places.

![A window held over another, with the choices Stack, Split and Swap](assets/screenshots/drop.webp)

A split stays together on the canvas and opens on the whole screen. Drag the line between the two to resize them. The two sides can scroll together, and Wipe Compare lays one over the other so you can spot what differs.

![A Chrome window and a Safari window side by side](assets/screenshots/split.webp)

For a bigger group, select the windows and put a zone around them, with a name and a colour. You can drag or hide the whole zone at once, or have it hide itself while a browser window is in a call or recording.

Scenes (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>J</kbd>) save a layout and bring it back, even after a restart. You can also park a workspace: Chukki saves the page you have open in each window, closes the windows, and opens those pages again when you wake it. Other tabs in them do not come back, and private or hidden windows are left alone.

### Find things

The Command Bar searches your windows and Chukki's own commands. Type `>` to see only the commands. Pick Tabs to search every open tab. Paste an address to open it, or press <kbd>Option</kbd> <kbd>Return</kbd> to open it in a split.

![The Command Bar with the windows and tabs that match](assets/screenshots/command.webp)

Click `+` for a new window in any browser or profile, private or not. If you copied a few links, press <kbd>Command</kbd> <kbd>V</kbd> on the empty canvas to open them all.

![The launcher with Chrome, Safari, Safari Technology Preview, Firefox, Brave, Edge and Dia](assets/screenshots/launcher.webp)

### Get things out of a page

Chukki can take a screenshot of one window, or record it as a video. Menus and tooltips that are open stay in the picture. <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Shift</kbd> <kbd>O</kbd> copies the text it can read in a window, including text in images.

![The card that comes up after a screenshot, with the picture and what you can do with it](assets/screenshots/capture.webp)

To send a page to someone, or to an AI chat in another window, hold <kbd>Option</kbd> and drag its title onto that window. Chukki pastes the link there.

You can also pin a cutout, a small card that shows one part of a page while you work elsewhere. Or ask Chukki to watch a page and tell you when it changes. Both follow the window, so pin that window as Always Live to have them up to date.

![Six windows on the canvas, and a cutout of the jellyfish page in the corner](assets/screenshots/cutout.webp)

### Calls and quiet time

Hide a window and it turns to frosted glass. Its title goes too, no click or key gets in, and it stays hidden after a restart.

![Six windows, one of them hidden behind frosted glass](assets/screenshots/hide.webp)

Zen Mode (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>Z</kbd>) folds the toolbar, map and playing bar into one small pill.

### Music and video

The playing bar controls whatever is playing in your browsers, Music or Spotify. It has an equalizer with [eight looks](assets/screenshots/equalizer.webp), which is off until you turn it on. When you move away from a playing video, it carries on in the corner.

### Other apps

Chukki is made for browsers, but you can let other apps onto the canvas too, such as Slack, Figma, VS Code or your terminal. Pick them in Settings > General > Canvas Apps. All of them are off at first.

Any window can go out to your desktop and come back. Press <kbd>Control</kbd> <kbd>Option</kbd> <kbd>B</kbd> in it to bring it back.

### Looks

There are 13 backgrounds, one of them your own desktop picture, and you can add up to 50 images. Pictures can be sharp, clear glass or frosted glass.

<p align="center">
  <img src="assets/screenshots/themes.webp" width="560" alt="The background picker in Settings, with 13 backgrounds and a place to add your own images">
</p>

### Smaller things

- <kbd>Control</kbd> <kbd>Option</kbd> <kbd>Shift</kbd> <kbd>D</kbd> puts a window next to the one you used before it.
- Hold <kbd>Option</kbd> over a window to peek at it without going in.
- The Tab Drawer lists the tabs of one window. You can open one from there, or close the duplicates.
- Filter Lenses (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>\</kbd>) dim everything but one browser, one profile or your private windows.
- Switch Browser opens the same page in another browser, in the same place.
- Always Live keeps a video or a dashboard running while you work somewhere else.
- Window Size shows a page as it looks on a phone, a tablet or a laptop.
- Smart Rules can stack windows by site for you. They are off until you turn them on.
- Lock Layout (<kbd>Control</kbd> <kbd>Option</kbd> <kbd>L</kbd>) stops you from moving things by accident, and <kbd>Command</kbd> <kbd>Z</kbd> takes back what you did move.
- Chukki asks before it closes a window with more than one tab.
- The canvas and its menus work with a mouse, the keyboard and VoiceOver.

## How it works

1. Chukki creates a display that you can't see, and moves your browser windows onto it. Each browser thinks it is on a normal screen, so it keeps drawing.
2. macOS's ScreenCaptureKit sends a live picture of each window, and the canvas shows those pictures as tiles.
3. When you go into a tile, your pointer moves to the same spot in the real window. The browser itself handles hover, clicks, scrolling and typing.
4. When you quit, the windows go back to where they were.

Chukki doesn't change your browsers or read their files. The hidden display uses a private macOS interface (`CGVirtualDisplay`), because there is no public one.

There is an [optional Chrome extension](extension/README.md) that tells Chukki which tabs are open. It talks to the app on your Mac and nowhere else, and it is off by default.

[How it works](docs/how-it-works.md) has the details.

## Performance

Measured on one Apple silicon MacBook with a 120 Hz display. Expect other numbers on your Mac.

| What | Measured |
| --- | --- |
| From launch until the hidden display is ready | about 5 seconds |
| A video going full screen | about 0.4 seconds to a live picture |
| Quit | off your screen in under a second, then about 6 seconds in the background |

The hidden display costs memory. It belongs to macOS's WindowServer process, so you won't see it next to Chukki in Activity Monitor. In Settings > Canvas you can choose whether 1, 2 or 4 windows stay live. The others get a new picture every 15 to 60 seconds.

At 20% battery or in Low Power Mode, Chukki slows down the windows you aren't using.

If something feels slow, turn on Debug Mode in Settings > General. It records late frames and what your Mac was doing at the time. The files stay on your Mac.

## Limitations

- Protected video, such as Netflix, can be black on the canvas. Chukki offers to move that window out to your desktop.
- While a video plays in full screen, the other windows pause.
- Locked Private Browsing in Safari asks for Touch ID or your password. Chukki steps back for that and returns when you are done.
- How well tab search works depends on the browser and its version.
- Stage Manager is off while Chukki runs, and comes back when you quit.
- There is a build for Intel Macs, but nobody has tested it on one.
- After you quit, let Chukki finish in the background and don't force quit it. macOS can end your session when a display vanishes in the middle of another change.

## Build it yourself

You need the Xcode 27 command line tools. There are no packages to install.

```sh
git clone https://github.com/ganapativs/chukki.git
cd chukki
scripts/build.sh
open Chukki.app
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers how to make a change, and [docs/development.md](docs/development.md) has the test commands.

## The name

Chukki means dot in Kannada and Telugu. The icon has four of them, one for each fingertip of the tap that takes you into a window.

## Further reading

- [Introducing Chukki: live browser windows on one infinite canvas](https://meetguns.com/blog/chukki-browser-windows-on-an-infinite-canvas): why it exists and how the hidden display works.
- [Chukki, from browser canvas to Mac workdesk](https://meetguns.com/blog/chukki-from-browser-canvas-to-mac-workdesk): how it grew a Command Bar, capture, Vision OCR, cutouts and opt-in apps.

## License

[MIT](LICENSE). Chukki is not affiliated with Google, Apple, Mozilla, Brave, Microsoft or The Browser Company.
