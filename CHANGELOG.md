# Changelog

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
