# Chukki design spec

Mode: Operate. Frame rule: while the view moves, the app sets only position, transform and opacity; other animations run in the render server.

## 1. Tokens

**Colour (Graphite, the default).**

| Token | Value |
| --- | --- |
| canvas / canvas light | #0D0E10 / #24262B (overhead lamp, section 2) |
| placeholder tile | #1A1A1D; text inside it white 0.62 |
| ink primary, secondary, tertiary | dark themes 0.92, 0.62, 0.58; Paper 0.92, 0.72, 0.66 (each 4.5:1 or better on every theme's surfaces, proven by `--selfcheck`) |
| key cap fill | ink 0.10 |
| accent | `NSColor.controlAccentColor` for rings, lines and marks; text on the accent sits on `selectedContentBackgroundColor` in `alternateSelectedControlTextColor` |
| modal veil | black 0.55 over the blur (Paper 0.10): small words on the glass keep 4.5:1 over a white page |
| danger | dark #FF7870, Paper #A61C1C (icon and pill ink, 4.5:1+ over composited danger pill + context box); destructive button fill dark #CE302A, Paper #C62828 with pure white text (5.1:1 / 5.6:1) |
| scrim | black 0.35 |

Tile colours, dark themes: Red #F65A5C, Orange #FA9A1E, Yellow #F7E05A, Green #2CC76F, Mint #7DF0E0, Blue #7FB5FF, Purple #BC69F2, Pink #FF8CC8. Paper: Red #C01A3A, Orange #B85A08, Yellow #9A8600, Green #12934F, Mint #0B7068, Blue #0A86B8, Purple #6A2BC4, Pink #DE3F95. And None. Each is 3:1 or better on every surface of its themes, and text on it 4.5:1 (`--selfcheck`).

**Type.** System font, tabular numbers. Switcher field 20 regular (tracking -0.3). Empty-state title 22 semibold (-0.4). Sheet title 17 semibold (-0.2). Placeholder letter 24 semibold, strip letter 10 semibold. Panel title 13 semibold. Body and rows 13 regular; text on glass (toast, coach line) 13 medium. Name strip 12 medium. Key caps 11 semibold, sheet group heads 11 semibold (+0.3, secondary), captions 11 regular, badges 10 semibold.

**Spacing** 2, 4, 8, 12, 16, 24, 32, 48 pt. **Radii** (continuous): map block 2, key cap 5, button 8, tile 17 on macOS 26+ (10 on older macOS, `Chrome.radius`), swatch 10, switcher 16, toolbar 18, map and sheet 20.

**Edges.** Every glass panel has one static bezel: inside, a 1 pt ring white 0.16 at the top to 0.04 at the bottom; outside, a 0.5 pt line black 0.45 (Paper: ring white 0.70, line black 0.10). Increase Contrast: a 1 pt line of the ink at 0.5 instead.

**Shadow.** One shared 9-slice bitmap (black, blur 24, offset 0,-8, alpha 0.45; Paper 0.24 and a 1 pt edge of the ink at 0.10), a sibling layer per tile with `contentsCenter`: no shadow pass.

**Motion.** `CASpringAnimation(perceptualDuration:bounce:)`, bounce = 1 - damping. Ease-out curve = (0.23, 1, 0.32, 1).

| Token | Spring (response s, damping) or time | Property |
| --- | --- | --- |
| camera.flight | damping 0.955 (0.004% past its end: not visible, lands 17% sooner) per part (screen place, ln zoom), per frame (`Fly`, `Tokens.Flight`). Response by distance D (W = view width): 0.16 + 0.035 log2(D / 1.2 W), 0.16 to 0.215 s. The clock starts with the first frame on the screen; the window gets its new size in the last 5%. A new flight keeps the speed the view has. Out is in, backwards: the place in the middle goes straight to where it ends, never away first | world position, transform |
| camera.arc | flights over 1.2 W with under 2x zoom change: zoom dips by max(0.4, 1.2 W / D) mid-way, on sin(pi p) | world transform |
| camera.dim | long flights only: others to 0.72 in 90 ms, back in 120 ms from 95% of the way; cubic ease-out, from the value shown now | tile and strip opacity |
| camera.band | pinch or Command-scroll past 6% or 100%: gives at 0.55 and less, at most 25% past; back on 0.16 s critically damped | world transform |
| camera.coast | speed over your hand's last 80 ms, none if it stopped for 50 ms. Drag let go over 150 pt/s: decays as e^(-2 t); pinch let go over 0.8 ln/s: 0.12 s of its speed further; a pinch that ends in a window flies in at that speed | world position, transform |
| tile.appear | square blocks in a diagonal wave, 0.18 s sweep and 0.12 s a block, as the tile grows on 0.18, 0.92. Off the screen, a third one at once, or Reduce Motion: a 120 ms fade | mask, scale 0.98 to 1 |
| tile.close | the same blocks, out: 0.12 s sweep and 0.08 s a block. Reduce Motion: a 120 ms fade | mask, scale to 0.96 |
| focus.ring | 1 ms | ring opacity |
| pile.fan / pile.gather | 0.18, 0.94 / 0.16, 0.92 (a drop after a drag: 0.26, 0.72); card turn 0.26, 0.78; stagger 10 ms | position, rotation |
| pile.peek | 0.16, 0.95 after 250 ms on the badge (no overshoot without momentum; badge pop 0.2, 0.8 from scale 0.8); back on pile.gather | position, rotation |
| fan.others | 140 ms ease-out in after the deal, 200 ms out; additive, stays while the fan is open | tile, shadow and strip opacity |
| strip.hide | 50 ms, while a dragged tile covers the strip | strip opacity |
| snap.release | 0.13, 0.95 | position |
| arrange | 0.20, 0.94; stagger 0 ms | position |
| stagger cap | a wave takes at most 60 ms: delay = i x min(step, 0.06 / n) | |
| panel.open | sheet, first-run card and floating chrome reveal: 0.15, 1.0 (`barIn` 130 ms, `barOut` 100 ms, `uiEaseOut`); floating bars combine origin-anchored scale (`0.95`/`0.96`), vertical slide (`12–14 pt`) and transient inner-content Gaussian blur (`4.5 pt`, cleared to `nil` at rest; skipped under Reduce Motion / Reduce Transparency). Switcher, Launcher and Tab Drawer: none on open, whole on frame 0 | scale, transform, opacity |
| backdrop | 90 ms in, 80 ms out; the switcher: none (keyboard-opened, 100+ a day) | opacity; lens scale 1 to 0.985 |
| press | on pointer-down: 35 ms to 0.94; back 0.12, 1.0. Close mark: 0.5 on down. Reduce Motion: opacity 0.6 on down | button scale, opacity |
| hover | 1 ms in, 100 ms out; toolbar: ink 0.10 round fill, 0.16 pressed | fill |
| toast | in: y -4 to 0 on 0.15, 1.0, opacity 80 ms; out: y -4, 90 ms; a new toast sends the old one out this way in 50 ms | position, opacity |
| guide | 1 ms in, 90 ms out | opacity |
| theme.change | pour, 360 ms ease-out (section 12, item 5); grid or depth change, and Reduce Motion: 180 ms crossfade | mask path; grid opacity at 60% for 160 ms |

Motion off (Settings > Appearance > Animations, or the Mac's own Reduce Motion; one flag, `calm`): every move, fade and cut is at its end by the next frame. Each length in `Tokens` goes through `Tokens.time`, 1 ms then and never 0, which Core Animation reads as 0.25 s. No springs, sweep, pour, peek, ripple, dim or new-window ring; the equalizer stands still. Where a row of this file says "Reduce Motion: a fade" or a crossfade, it is this 1 ms one. Increase contrast: tertiary ink as secondary, focus ring 2.5 pt, key cap fill 0.22, glass edge a 1 pt line of the ink at 0.5. Reduce transparency: materials become solid (#1C1C1F, light #ECECEA); the finishes stay (a still, opaque picture, dark enough for its text).

## 2. Themes and depth

A theme sets palette and background. Grids move with the canvas (today's replicator); backdrops are one layer fixed to the window. Thirteen built-in themes ship across Minimal, Craft and Light (`Dawn`, `Paper`). `Chukki` is the default. Seven legacy themes migrate cleanly through `Theme.renamed` (16 aliases total). `CustomWallStore` stores up to 50 user-imported wallpapers under `Your Images` (`custom:<id>`) with EXIF-aware sizing capped at 3840x2160 (never upscaling), 304x202 thumbnails, Rec.709 light/dark polarity, and atomic `index.json` + `.bak` recovery. Settings > Appearance drives every control strictly from `Theme`'s capability flags (`supportsFinish`, `supportsVariants`, `supportsParallax`, `supportsLightAngle`, `supportsColourWells`, `supportsGrid`, `supportsRipple`, `hasCustomizations`), hiding unusable controls on photo worlds, custom images, and `Void`.

| Theme | Recipe | Tunable |
| --- | --- | --- |
| **Graphite (default)** | overhead lamp: #0D0E10, radial #24262B from (0.5, 1.08), radii to (1.3, 0.05); dots white 0.12, every 4th 0.28 | colours, grid style |
| Blueprint | #0A1A33, radial #10284D; lines #6FB7FF 0.10 / 0.22; ink #DCEBFF | colours, grid style |
| Dusk | axial `CAGradientLayer` #2B1763, #102A52, #07070A at 135 degrees; dots 0.12, every 4th 0.22 | 2 or 3 colours, angle |
| Ember | warm mesh: blobs #E8552B, #C2185B, #FFA040, #A3202E (0.30) on #0D0807, soft radial fades drawn at 1/4 size and stretched, one step of noise against bands; grid off | colours, grid style |
| Tide | cold mesh, made the same way: #0FB5AE, #1F6FEB, #35C88A, #4B3FD1 (0.34) on #03090F; grid off | colours, grid style |
| Dawn (light) | light mesh: #FFD2B3, #FFCBDD, #DCD2FF, #C4E3FF (0.45) on #FDFAF7; ink #1D1D1F; `.aqua`; edge and shadow as Paper; grid off | colours, grid style |
| Topo | a map at night: #06110F, radial #0E2720 from the upper left; contour lines of #8FE3BE at 0.17, a 384 pt tile (2 px per point), 1.5 px lines, every 5th level full strength, the rest 0.6; grid off | colours, grid style |
| Wave | seigaiha on red lacquer: #1C070C, radial #3E101A from the upper right; fans of radius 32 pt, 4 rings each, #F0B08C at 0.16, a 256 x 128 pt tile; grid off | colours, grid style |
| Halftone | warm print: one bitmap at 1 pixel per cell, nearest filter; Bayer 8x8 dither of #3A352E cells on #0A0A0A, coverage 0.6 x (1 - d / 0.8)^1.2 from the top left corner, or from the last click on the canvas (section 12, item 7); ink #F2EEE6; grid off by default | cell size (Small 1 pt, the default; Medium 2; Large 3), colours, grid style |
| Desktop | your desktop picture at the screen's own pixels, the part that lies under the window, so the canvas looks like the Mac's desktop; Sharp: no blur, no dim; no vignette; taken again when the wallpaper changes, or after half an hour, and never during a swipe between desktops, kept in Application Support for a full screen Space (it has no desktop picture of its own); text #1D1D1F on a light picture, white on a dark one; grid off | finish, grid style |
| Void | lights off: #000000, no grid, light or shadow; every window gets a 1 pt hairline of white 0.10 | none |
| Paper (light) | #F2F1ED, radial #FAFAF8; dots black 0.14; ink #1D1D1F; `.aqua`; every window a 1 pt hairline of the ink at 0.10, shadow 0.24 | colours, grid style |

A texture is drawn once into one small tile and repeated by a replicator layer fixed to the window (cell opacity sets the strength, so nothing is drawn off screen); it never changes while the view moves.

**Finish.** Sharp (default), Clear, Frosted, for a theme that shows a picture: Desktop and Your Images. One setting for all of them. Drawn themes have none: a blurred gradient looks the same and a grid turns to fog; Citadel's three planes would need three blurs. Clear and Frosted are one still picture at half the window's points (Desktop: the screen's), blurred by 12 or 48 pt, saturation 1.2 or 1.35, made once off the main thread, so a frame costs what it does on Sharp. **See-through window** (off; Desktop only): while Chukki is a window it has no background at all, and macOS blurs what lies behind it, other apps too. This is free at rest and costs the graphics chip while the canvas moves. The picture takes over, with the same look, in full screen (macOS has nothing behind it there), with Reduce Transparency, and while there is no hidden display (the browsers' own windows would show, each seen twice). A white page can lie behind, so its tint is never under 0.35, names have their soft shade, and a number stands on the theme's base at 0.6. **Strength**, 0 to 100%: 50 is the finish as meant, 100 twice that. **Tint**, 0 to 100%: from what the names need to nine tenths. Desktop's stays lined up with the desktop beside the window, and in full screen it is made from the kept copy. The picture is darkened (a light one: whitened) by as much as text at 0.92 needs for 4.5:1 on all but its worst hundredth, and no more; so on glass every text on the canvas has 0.92 and no shade under it. A new finish is the 180 ms fade of theme.change and takes no new look at the screen. Swatches stay sharp, so you can tell the pictures apart. The panels are the system's own glass, and macOS sets how clear that is: no control of ours. The Glass theme of 1.9 is Desktop, Frosted, with its dots.

Grid spacing 40 pt (world). Radial themes (Graphite, Blueprint, Paper) have a second, wider light (radii 1.8 times, 60% of the light): as you zoom out the lamp gives way to it, a camera pulling back (part of the depth effect; one opacity per frame).

**Swatch** (Settings, 150x100 pt, 3 columns): the light as a 600x400 pt window has it, scaled down; the grid as at 50% zoom (20 pt, dots 1.5 pt, lines 0.5 pt, alphas 1.5 times, at most 0.45); one small tile 64x40 with its shadow and edge and a bar for its name. Selected: 2 pt accent ring 3 pt out; under the pointer the same ring in ink at 0.25; keyboard focus: the same ring at 0.45. Drawn 2 s after launch and kept, so the pane opens complete.

**Each blur, and why a pan does not pay for it.**

1. Toolbar and map: system glass, the only live blur over moving content (about 1% of the screen). If the tour shows late frames, go solid while moving.
2. Modal backdrop (switcher, shortcut sheet, first-run card): full-window `NSVisualEffectView` (`.fullScreenUI`) under the modal veil. While it shows, the camera is locked and tiles drop to 1 picture a second: blur over still content.
3. Settings window: system material over a canvas you are not moving. Its lines, notes and button fills are the system's own levels: never set a text colour for a whole pane, the lines take it. Buttons are capsules; a row of choices is at the large size, where the system rounds it fully. On the glass of the tour and the report: `onGlass()`.
4. Depth effect: a radial vignette under the world (black 0 to 0.45 at the corners), opacity follows zoom (0 at 100%, 1 at 20%). On a long jump (over 1.2 view widths), other tiles fade to 0.72 and back to 1 over 300 ms from 95% of the way (`camera.dim`): render-server animations, each from the value shown now. Tiles at rest stay at 1, pixel sharp.
5. Lens: a layer above the world that modal surfaces scale to 0.985; the camera never sets it.

## 3. Grid, snap, guides, layouts

- Snap to grid: on release, the top-left corner goes to the nearest 40 pt world point within 8 screen points, unless a guide caught it.
- Guides during a drag: edges and centres of tiles within one screen of the view, and equal gaps (a repeated gap, or the standard 120 pt). Snap at 8 screen points, release at 12, no easing: the hand leads.
- Look: 1 pt accent lines (0.9), spanning both tiles plus 24 pt; equal gaps get 6 pt end ticks and a capsule label ("120"). Screen-space overlay; a drag sets position and bounds only.
- Haptic `.snap` once per new snap. Hold Command while dragging: no snapping.
- Haptics and sound (`Feel`, `haptic`, and `SoundFX` in `Toast.swift` and `SoundFX.swift`; settings `haptics`, `soundFX`, `soundVolume`): a call names what happened, never a pattern, so the same kind of action feels and sounds the same everywhere. Lightest first: `pass`, `snap`, `press`, `change`, `limit`, `land`. Feedback coalesces behind a 45 ms cadence gate so one action gives at most one pulse and one synthesized cue, and never fires per frame, from a timer, or for changes you did not cause. macOS plays haptics only while a finger rests on a supporting trackpad.

Arrange, then the camera fits all. Command-Z puts every tile back.

| Layout | Key | Rule |
| --- | --- | --- |
| Grid | ⌃⌥G | today's grid, jump-key order |
| By profile | ⌃⌥P | one row per profile, incognito last; each row by recent use |
| Around this window | ⌃⌥F | focus tile in the middle, others in a ring, most recent nearest |
| By last use | ⌃⌥T | one row, oldest left, newest right where the view lands |
| Fill screen | ⌃⌥R | the windows fill the screen at 100% zoom, each scaled, never past its real size; too many: Grid |

## 4. Tiles

**Name strip** (28 pt on screen): max 3 left slots, key cap (colour-tinted when set, or an 8×8 dot when unnumbered & coloured), 1 priority status mark (`audioPin` / `audio` / `recording` > `pin` > `saver` leaf), and profile initial (auto-hidden when `W < 280`) + title (custom name replaces page title directly). On hover at the right, up to 4 icons tightly packed at 22 pt pitch: Hide Contents (`eye.slash`, `eye` while hidden, not shown at `W < 260`), Focus (`arrow.up.left.and.arrow.down.right`, hidden `W < 220`; a half of a split has none, a click opens it, and keeps its eye down to 220), More (`ellipsis`, hidden `W < 180`), and Close (`xmark`). A shared highlight plate glides (`position.x`, 120 ms ease-out) across hovered buttons on the same strip. While a tile is dragged, a strip it covers fades out (80 ms) and back.

| State | Look |
| --- | --- |
| Hover strip | ink primary; the actions fade in, 80 ms |
| Pointed at | the focus ring in ink at 0.5 (0.9 with Increase Contrast), in 80 ms, out 150 ms, while the view shows the window smaller than near full, at any zoom of the canvas (Magic Fit leaves it at 100% with small windows): the four-finger tap, the two-finger double-tap, Option-Tab and every key that names no window (Command-0, Control-Option-Return, close, move out, rename, share, copy link, the stack keys, Around This Window) act on this window; with none under the pointer, on the focus. A menu picked with the mouse means the focus, and a selection comes before both |
| Focus | 1.5 pt accent ring 2 pt outside the tile; key cap in accent. A coloured window: a 3 pt ring and the key cap in its colour, never the accent beside it |
| Pointer inside | ring stays; map and toolbar fade out; drawn pointer |
| Dragged | scale 1.015, shadow 0.75 |
| Stale (no picture for 3 s) | black 0.35; strip "Not updating. Click to make it live."; retry after 2 s, then click to restart |
| Preparing (launch) | the launch picture dimmed (black 0.30 on dark themes, white 0.16 on light) and a light on its bottom edge: a track 4 screen pt high at any zoom (white 0.22) with the new window's accent sweep, 1.2 s a pass; `inkTertiary` strip label with "Preparing window…" tooltip; a click stages that window first, with a soft 1.5 pt accent ring (`0.45`) and `.press` haptic. Live: the picture fades in (180 ms), the light goes (140 ms) and the dim lifts (320 ms), so the window lights up. Reduce Motion: the track alone, in the accent at 0.55, and no fades |
| Hidden (Hide Contents) | frosted glass of the window's own colours, an eye, "Hidden", "Click to show"; the strip says "Hidden window" (below) |
| Minimized in Chrome | black 0.5; "Minimized in Chrome. Click to bring it back." |
| Shared place | its last picture and its own title, a small leaf in the strip: "Saving power. Click the window to make it live." Chrome draws it again for each new picture. It has as many pixels as your screen shows of it. A new size (a half of a split dropped on a stack, a card taken out) or a nearer view gets a new picture as soon as the view rests, about 1.5 s |

**Loader.** Frame 0: placeholder at `freeSpot` (fill #1A1A1D, Paper #E4E3DF; text white 0.62, Paper black 0.62), strip "New window · <profile>" for the whole wait, `tile.appear`, flight. Its face is the window to come, made once: title band 38 pt (0.04) with 3 dots of 12 pt (0.14), toolbar band 38 pt (0.025) with an address field (x 132, 0.42 wide, 24 tall, 0.06), a 2 pt progress track at its foot; in the middle the profile's letter in a 56 pt circle (incognito `eyeglasses`), the profile name (22 semibold; none: "New window") and one line (13 regular). 150 ms: the sweep (an accent gradient 0.3 of the width runs along the track every 1.2 s) and "Opening a new window in Chrome…". 3 s: "Chrome is slow to answer. Still waiting." 12 s or a refusal: the sweep stops, tile shakes (3 times, 6 pt, 300 ms), `tile.close`, toast, and the view goes back to where you asked from (unless you moved it). On arrival: the face and sweep move to the real window, and its first picture fades in over them (180 ms). Reduce Motion: no sweep.

**Box select.** A drag over empty canvas draws a box around windows, and their marks follow it. The selection's bar and its count come when you let go: built during the drag, its glass held a frame. A bar that is already there keeps up.

**Right-click a selection:** Arrange, Stack, Colour, Copy Links, Share, Move Out, Close. A selection that is one whole stack has Unstack (Separate for a split) in place of Stack, here and in the selection's bar.

**Hide Contents** (`Conceal.swift`). The eye on the strip, ⌃⌥H, the strip's menu, the Window menu; several selected: all, and they show again when all are hidden. For a shared screen, a call, or a page you do not want to look at. It holds the same alone, in a stack, in a split, near full and in focus, and over a restart, from the first frame.

- Glass: the picture at 96 pixels, blurred over 8% of them, saturation 2.6, under the placeholder's colour at 0.74 (text on it is 4.5:1 or better over any page, by a test; solid with Reduce Transparency or Increase Contrast). In the middle a 56 pt circle with the eye, "Hidden" (22 semibold), "Click to show" (13), all a third larger than the new window's face.
- Motion: it grows out of the point you pressed as a circle with a soft edge (0.18 s, the film's curve) and draws back into the point you show it from (0.14 s); pressed again half way it turns round. On a click the eye opens at once, and the glass waits for the first live picture, 0.6 s at most. Reduce Motion: a fade.
- What it promises: no readable picture is left on the tile, so the switcher, a stack's backdrop and the small video have none; the page's title is in no strip, list, tooltip or search; no pointer and no key goes in, and going to it by key shows the glass near full. Its stream stops; the page goes on, sound too, and the playing bar still names what plays. A name you gave the window stays. After the browser itself restarts, a hidden window is known again by its title; while one is still missing (60 s at most), any window of that browser the canvas does not know is hidden too. The same holds for a window you close and open again while Chukki runs, and for the browser's next start after that, not the ones after it. The playing bar names the song, never the page's own title. Key `concealed`.

**Right-click the strip:** Rename…, Window Size, Colour, Stack With, Split With, Swap With, Unstack, Hide Contents, Move Out of Chukki, Close Window. Dividers part what acts on the window, on the browser and on the picture. A half of a split has neither Window Size nor Split With, Open Split in place of Fit and Focus, Swap Sides, and Separate in place of Unstack. A stack of three or more has Take Out of Stack: that card goes to the free spot right of it. A line means the one card; Whole Stack (Both Windows for a split) has Hide Contents, Copy Links, Move Out and Close for all of them. Colour shows as a 2 pt edge at full strength, a tint of 0.24 in the key cap, the name's pill and the map block. With the keyboard the edge goes (120 ms) and the ring takes the colour; a new colour eases in, 160 ms. Key `colours`. Notes and emoji: out of scope. While you rename, the title under the field is away: the field lets light through.

## 5. Stacks

- Form: drag a tile over 40% of another; the target rings and scales to 0.98 and offers Stack, Split or Swap (below). Release on Stack: `pile.gather`.
- Rest: top card flat and sharp; up to 3 below, rotated -2, +1.5, -2.6 degrees. Each is shown no larger than the top card and its bottom right corner lies one step past the card above, so a stack has one outline whatever sizes its windows have, and a stack of 30 is no larger than one of 4. The step is 24 world points at 50% zoom and closer and doubles per halving below that (at most 192), laid again at rest. Beside a near window the step and the turn shrink (to 0.2 at least) so that 24 points stay free. Hidden cards: 1 picture a second.
- Your own scale: what a stack shows a window at is lent (`fitted`, `ownZoom`). Places, undo, the size menu and the way out of the stack use your own.
- Badge: `square.stack` and the count. Strip: the top card's own name; VoiceOver adds "stack of 3" and the action "Fan Out Stack". Cards under the top: a 1 pt edge of the ink at 0.22 (a colour's own edge wins).
- Handle: a capsule of 24 points on the middle of the top card's bottom edge, solid fill, 1 pt edge, the mark and the count. Under the pointer it says "Show all 5" and the cards peek. It goes while the pointer is over the page (24 points round it excepted), while you work in the window, near full size and under 64 points of width.
- Peek: the pointer rests 250 ms on the badge or the handle, the cards under the top slide 10 screen points a step further and turn 1.5 times (spring 0.22, 0.9); back on `pile.gather` when it leaves. Reduce Motion: none.
- Open: the handle, the badge or ⌃⌥S. The cards ride to the places Fill Screen would give them (`fanPlan`): rows with one top and one bottom, 32 points apart, 56 points of air round them, clear of the toolbar and the map. The view does not move, so the stack closes into the spot you opened it from; it zooms only when a card would leave the scales 10% to 200%.
- Backdrop: the other windows go (200 ms in, 300 ms out) and one still picture of them, blurred by 14 points, stays under the theme's base colour at 0.80 (a dark theme's 45% darker). Still, not live: nothing is drawn per frame while you zoom and scroll over it. Titles on it are 4.5:1 or more in each theme (selfCheck). Reduce Transparency, Increase Contrast: the colour alone, solid.
- An open stack is a canvas of its own: the ring under the pointer, a click, the four-finger tap (back to this view), the strip's marks, a side (the window's real size; the scale is the layout's, so no corner), ⌃⌥ arrows from card to card. It stays open while you work in a card. A press outside, Escape, ⌃⌥S or going to another window closes it; arrows and Return close it with that card on top. Command-click selection is off in it.
- Arrange: Fill Screen gives a stack its whole cell, spread and all; Grid, Around and Recent move it with its cards.
- Tear off: drag a card out of the fan, or Option-drag the pile's strip. Past 64 screen points the card lifts and the pile closes.
- What a drop offers: a window held over 40% of another (of the smaller of the two) shows a solid capsule on the other's middle: Stack, Split, Swap. The part your hand is over picks one (on a small window, its thirds); 6 points of rest at each border. Split: a frame with a line down its middle shows what the two will take. An accent plate slides under the choice (`hoverOut`, one tick), and for Swap a frame shows where the other window goes and how large. Release: `tile.arrange`, undo "Swap". Each window fits whole into the other's place, titles in line, never past its real size; a second swap puts both back. Command held: no choice, it lies where you put it. All you can hold (a window, a stack, a split, a card or a half you pulled out) gets the choice over all it can lie on. A stack and a split swap as one, and the frame of a split has its line. One window over a split is about the half under your hand: the ring and the capsule are on that half and go along to the other (`hoverOut`), and Swap puts your window in its place, the split stays. With a split on either side there is no Split: it has room for two, so the capsule has two parts. A card out of a stack left no place, so what it swaps with goes to the free spot nearest to the stack.
- Move: drag the strip, all cards follow. Jump arrows treat a pile as one tile; a jump key for a hidden card brings it on top. Key `stacks`.
- Split: a stack of two whose cards lie side by side, 6 points apart, tops in line, each with its own strip. Made by a drop, Split With, Split in the selection's bar or ⌃⌥D; each window keeps the side it was on. On the canvas it is one thing: one ring, one block for every layout, both halves move, and its handle, the split's mark on the middle of its bottom edge, says "Open split" under the pointer. It takes no third window: a drop changes places with a half, or makes a stack of all three. Its corners on the left scale it; the halves have no sides to pull.
- An open split fills your screen like a window in focus: a tap on either half, its handle, ⌃⌥D or ⌃⌥S opens it. Both halves are live, each at its own place on the hidden display, so it needs two Live Windows. No scroll or drag moves the view. A tap, Escape, ⌃⌥D, the seam's cross, Command-scroll or a pinch leaves it, and it is one split again at its place. Its windows keep the size of a half, so the way in and out asks the browsers for nothing. The seam's handle is always there, in the middle (3.5 x 48 pt, 0.8): under the pointer it grows to 5 x 56 and a 2 pt line shows the whole seam, in your hand it is 5 x 72. The bar comes 160 ms later, 80 pt under the middle, so no button lies where you take hold. It goes when the pointer leaves and after 1.5 s of rest, 5 s on its buttons, and stays while its menu is open. The bar: 164 x 30 pt, the ratio, swap, more and cross; the two names with their crosses stand over it. Each button has a tooltip.
- The seam in your hand: one half grows as the other shrinks, on every frame, and both browsers lay their pages out as you go. A picture is never scaled and never fades into the next. Each page lies still at its own side of the screen, and the seam slides over their inner edges: the page that grows is laid out 70 ms ahead of your hand, the one that shrinks follows behind, so no half is ever wider than its page and no background shows. A page that is late holds the seam, which then catches up in a few frames and never leaps. One that draws nothing for 0.3 s lets go of it, and goes on in its edge's colour. Any ratio, 500 points a half at least, with a soft pull within 12 points of 35 / 65, 50 / 50 and 65 / 35 and a tap there. The buttons go and the ratio stands alone under the handle. It stays where you let go; a throw takes it on. A click on the handle goes to the next of the three: the page that grows takes its last width at once, and the seam uncovers it. VoiceOver: a splitter, 5 of 100 a step. Two windows on one place of the hidden display (one Live Window) take their size when you let go
- Swap Sides (⌃⌥X, the menu of a half, the View menu) turns the open split or the one you point at. On the canvas both halves ride at once, the wide side stays on its side, and Undo turns it back.
- A split ends when its two windows are no stack of their own: Separate, a half pulled out with Option, a third card, a closed window. Each window then has the size it had before. Undo brings it back. Key `splits`.

## 6. Teleport

- ⌃⌥K anywhere, ⌘K while the canvas has the keyboard (in a page ⌘K is the page's own), toolbar `magnifyingglass`, or View > Go to Window.
- The panel is whole on the first frame (no fade, no scale), and so is the backdrop; the lens does not move. 640 wide, 80 + 44 x rows tall (4 to 7 rows, counted at open), at 28% from the top. Left: field ("Go to a window") and rows (dot, key cap, name, title and profile). Right: live picture of the selected row, 288 wide in the tiles' shape, centred in a 216 pt slot, 0.5 pt edge of the ink at 0.12, no fill (the tile's own surface, no new stream). The dot's column is kept in every row, so key caps line up; the detail drops a title that equals the name; a title's own trailing dots go before the cut. Nothing under the picture repeats the row; no hint line.
- Empty query: most recent first, so Return goes back. Typing filters by subsequence over name, title, profile. Arrows, a scroll (one row per 12 pt), Return, Escape. More rows than fit: "4 of 14" at the end of the field. VoiceOver reads each new pick.
- History: ⌃⌥[ back, ⌃⌥] forward. ⌃⌥1 to 9 by number. ⌥Tab as the four-finger tap: the window you point at, else all windows and back.
- Map at rest (opt-in, `showMap`, default off): anchored **top-right**, growing downward out of its top-right corner from 176 × 36 pt to 208 × 136 pt after 50 ms hover (collapses 0.2 s after leave), keeping its zoom readout fixed on the top row. One spring (`panel.open`) moves the glass and all on it; Reduce Motion jumps directly. Setting `mapOpen` keeps it open. `rightDockClearance()` shifts it left if the macOS Dock sits on the right edge.
- Map: piles as stacked blocks, tiles in their colour at 0.85; the view's ring is the 1.5 pt accent border only, held inside the map (a view of every window rings the whole map); the zoom readout is a button (click, keyboard or VoiceOver) that fits all; it brightens under the pointer. While the view moves it changes in 10% steps, exact at rest.

## 7. Settings

⌘, or `gearshape`. Standard Settings window, 5 toolbar panes, live changes (Live windows too, after about 6 s: a hidden display of the new width takes over). 26 controls, and one stored point with no control.

| Pane | Control | Default | Key |
| --- | --- | --- | --- |
| Appearance | World (13 built-in swatches plus up to 50 imported images in Your Images, 4 columns, category filter pills: All, Minimal, Craft, Light, Your Images) | Chukki | `theme` |
| Appearance | Finish: Sharp, Clear, Frosted (shown only when `supportsFinish`: Desktop, Your Images) | Sharp | `finish` |
| Appearance | Strength, Tint (0 to 100%; shown on Clear and Frosted) | 50, 0 | `glassStrength`, `glassTint` |
| Appearance | See-through window (Desktop on Clear and Frosted; off, since the window server took 91% of a core with it beside a playing video, against 43 to 51% without; another theme with glass shows Use Desktop in its place, since Frosted on a photo was taken for the see-through one) | off | `seeThrough` |
| Appearance | World variant (1 to 8, plus Shuffle; shown only when `supportsVariants`: Ember, Tide, Dawn, Citadel) | 0 | `bgVariant` |
| Appearance | 3D parallax strength (0 to 100%; shown only when `supportsParallax`: Citadel) | 60 | `bgParallax` |
| Appearance | Light angle (0 to 360°; shown only when `supportsLightAngle`: Citadel) | per world (`""`) | `bgLightAngle` |
| Appearance | Halftone cell size: Small, Medium, Large (Halftone only) | Small | `halftoneCell` |
| Appearance | Gradient: 3 colour wells, angle (shown for Dusk only) | Dusk values | `gradient` |
| Appearance | Colours: the theme's own in wells (10 themes with `supportsColourWells`; hidden for Dusk, Desktop, Void, photo worlds, and Your Images), and Reset once you changed one. Each theme keeps its own. A colour that text cannot be read on goes towards black (a light theme: white) until it can | the theme's | `themeColours<Theme>` |
| Appearance | Grid: Dots, Lines, Off (hidden when `!supportsGrid`: Void) | per theme | `gridStyle` |
| Appearance | Animations (off and greyed while the Mac's Reduce Motion is on) | on | `motion` |
| Appearance | Depth effect | on | `depth` |
| Appearance | Ripple on click (hidden when `!supportsRipple`: Void and Halftone; greyed with animations off or grid off) | on | `ripple` |
| (none) | Halftone's light: "x,y" in 0...1 of the view from the top left, set by a click on the canvas | `0,0` (the corner) | `halftoneAt` |
| Canvas | Supported browser engines (default `All`: Chrome, Safari, Firefox, Brave, Edge, Dia, Safari Tech Preview) | All | `browserEngines` |
| Canvas | Snap to grid | on | `snapGrid` |
| Canvas | Alignment guides | on | `guides` |
| Canvas | The small video window when its tab is out of view | on | `miniVideo` |
| Canvas | Auto-rescue protected video (`autoRescueDRM`) | off | `autoRescueDRM` |
| Canvas | Profile for new windows: Ask each time, or a profile | Ask each time | `newWindowProfile` |
| Canvas | Confirm before closing windows with multiple tabs (single-tab windows and standalone web apps close right away) | on | `confirmCloseMultiTab` |
| General | Open at login | off | `openAtLogin` |
| General | Show the canvas in full screen: it fills the screen at once, with no growing window and no message | on | `fullScreen` |
| General | Sound effects: All, Snaps, Off | Snaps | `soundFX` |
| General | Sound volume (0 to 100%) | 70 | `soundVolume` |
| General | Haptic feedback: All, Snaps (guides, sizes, limits), Off; a change plays a sample | Snaps | `haptics` |
| Canvas | A click opens the window in focus | off | `clickFocus` |
| Canvas | Show minimap (opt-in top-right map; nests `mapOpen` when enabled) | off | `showMap` |
| Canvas | Keep the map open | off | `mapOpen` |
| Canvas | Near-full backdrop: Blur, Dim, Canvas | Blur | `focusBackdrop` |
| Canvas | Toolbar position: Top (default), Left (legacy Center migrates to Top) | Top | `toolbarPlace` |
| Canvas | Clock when you zoom out | on | `clock` |
| Canvas | Save battery ("On battery, windows you are not using update at half speed.") | on | `batterySaver` |
| Canvas | Live windows: 1, 2 or 4 that update at the same time, together on one hidden display | 2 | `liveWindows` |
| Canvas | New picture for the others: 15 seconds, 30 seconds, 1 minute | 30 seconds | `saverEvery` |
| Music | Show what plays | on | `playBar` |
| Music | Equalizer | on | `equalizer` |
| Music | Colours: Classic (green, yellow, red), Aurora, Sunset, Ink, Cover (the picture's own) | Cover | `eqColours` |
| Music | In the small bar: Bars, Halo, Tide, Record | Bars | `eqSmall` |
| Music | Look: Lamps, Scope, Mirror, Ribbons, Hills, Ridges, Halftone, Beads | Mirror | `eqLook` |
| Shortcuts | Shortcut keys use: Control-Option, or Control-Option-Command (for VoiceOver) | Control-Option | `hotKeyMods` |
| General | Check for updates every day | on | `updates` |

Order: what you came for first. Appearance opens first, since the look is what people change; General is last, with what is set once, and its own first section is startup. A control stands below the one it depends on (the switcher's scope below its tabs), and two about one thing stand together (focus, video). Debug Mode is the last of all.

Shortcuts pane shows the sheet, in a list that scrolls. General also holds About: version, "Check Permissions". A Desktop that fell back to Graphite says why under the swatches (the desktop picture's folder needs access). Everything else is fixed in code.

**Shortcut sheet.** ⌘?, ⌃⌥/, or toolbar `keyboard`. Panel 840 wide and as tall as its list, over the backdrop, three columns: Move around, Go to, Windows, Arrange, Stacks, App (Show Grid is in Move around: it changes the view). Every row 20 pt tall, groups 6 apart: one 26 pt pitch. Every key in section 11, plus gestures with SF Symbols: scroll, pinch, double-click canvas, click a window, click, double-click or drag its name, Command-drag, Option-drag. Heads and gestures are in ink secondary, not the system's grey (3.2:1 on Ember's glass).

**The hint line goes.** In its place: the `keyboard` button and a first-run coach line above the toolbar: "Click a window to work in it. ⌃⌥K finds any window." It fades after the first click into a tile and the first jump; never after 3 launches. Key `coachDone`.

**Debug Mode** (General, last section; `Perf.swift`). One switch, off by default, and with it on a button that shows the files in Finder. The note says what is recorded, that it stays on this Mac for 7 days and 1 GB at most, and that it holds no titles and no addresses. Key `debugMode`.

## 8. Toolbar and placement

Top-center (default; optional bottom-left via `toolbarPlace`), compact 7-icon glass capsule (262 × 34 pt, radius 17 pt): `plus` (menu grows down when Top, up when Left), `rectangle.3.group` (All Windows), `wand.and.rays` (Magic Fit / Arrange; right-click for all layouts), `magnifyingglass` (Go to Window), divider, `lock.open`/`lock.fill` with its chevron (`chevron.down` when Top, `chevron.up` when Left), `menubar.arrow.up.rectangle` (Zen Mode; the eye means Hide Contents and nothing else), and `ellipsis` (overflow: Fit All with count/zoom, Arrange submenu, Scenes, Show Minimap toggle, Shortcuts, Settings). Moving the Command Pill to top-center leaves bottom-center 100% open for the macOS Dock and bottom-left clear for vertical-tab browsers. Zen Mode collapses the chrome into a single top-center capsule (30 pt tall, radius 15 pt, `chevron.down` when Top / `chevron.up` when Left). Clock sits top-left when Top (bottom-left beside the toolbar when Left). PlayBar sits flush bottom-right, honoring `rightDockClearance()` when the Dock is on the right.

**Focus overview & spacing.** `allView(_:)` fits every window plus its 28 pt top header strip below the top-center Command Pill so titles never clip behind it. While zooming in via click, gesture, Switcher, pinch, or Command-scroll, the top-center Command Pill (and Zen Pill) hides dynamically as soon as a window intersects it and covers 45% of the viewport (42% hysteresis on zoom-out), and hides on frame 0 of Focus Mode entry; resting over the top-center zone reveals it and moving away hides it again. Near-Full mode (`focusBackdrop`: Blur default / Dim / Canvas) activates at flight start using the stack fan's static ≤1024 px Gaussian blur behind narrow windows when another visible tile peeks into the viewport (skipped when a wide window already fills the screen), waiting for the haze before revealing the shade as one smooth ease-out and raising the focused tile above siblings so no neighbor draws unblurred over it.

**Live Cutouts.** Pinned crops lock aspect ratio (`0.2`–`8.0`) on the inner picture rect (`120×48` to `520×380` pt) rather than the outer padded frame across creation, drag, anchored resize, recrop, and restore. The top hover pill matches floating PiP styling and button order (`crop`, `pip.exit`, `xmark` at `24×22` pt) with transparent header wings passing clicks through to the canvas. Starting or adjusting a crop leaves the active tile, brings buried stack cards to the top, dismisses conflicting overlays, hides floating cutouts until commit/cancel, and glides off-screen or partially clipped tiles into view before mounting `CutoutCropOverlay`.

**Floating browser PiP.** While Chukki is visible in full screen, browser floating windows (such as Document PiP) stay on a hidden display so macOS never swipes away to the Desktop Space. Moving the pointer inside the PiP picture hands the real cursor to Chrome for native 120 fps hover, tooltips, clicks, right-clicks, and scrolling; a 22 pt top hover pill holds a drag grip, size menu (`⋯`), and hide (`×`). Dragging a PiP or MiniPlayer drops and keeps it anywhere on screen (flicks project gently and clamp inside dock/notch margins, scaling proportionally on resize); `"Move to next corner"` returns to corner snapping. `Settings` panes scroll vertically clamped to the screen's visible height so no tab overflows off-screen.

**Lock.** One click locks Pan and Zoom, Window Positions, Window Sizes and Arrange and Stack; again unlocks all. ⌃⌥L and Arrange › Lock Layout do the same. Work inside a window and focus mode never lock. With Pan and Zoom locked the view stays where you locked it: Go To, the map and a four-finger tap reach only the windows in it, and All Windows says the view is locked. A try at a held part: a window dragged by its name gives up to about 33 pt (rubber band) and springs back on snap.release; a corner, a side and the canvas stay; the lock grows to 1.18 and settles (240 ms, ease-out; Reduce Motion: none) and a toast names the part with Unlock, at most once in 2 s. The first lock ever shows one line of help. Hover: a round fill of the ink at 0.10. The hand rests bottom left; the map sits opposite. Web pages put chat buttons and controls in those corners, so while the pointer is in a tile that covers the toolbar or the map, that one fades out and slides 16 points down (Reduce Motion: the fade only; Core Animation, nothing per frame); it stays hidden while the pointer is anywhere in that tile, the bottom corners too, and comes back when the pointer leaves the tile onto the canvas (out in 140 ms, in in 150 ms, ease-out). It never comes out over Chrome's own buttons; once out it stays while the pointer is within 64 points of it, also over the tile. Throw the pointer to a bottom corner: it lands on the canvas air beside the bar. With the pointer in no tile both always show. A faded bar stays in VoiceOver's list. The coach line fades whenever the pointer is in a tile. Tooltips (500 ms) give name and key. Right-click the canvas: New Window Here, Arrange, Go to Window. Window at least 860x600.

**The shelf** (`Shelf.swift`). One line, 36 points high, 16 from the edges. Bottom left stands what you do: the toolbar, then the clock on the same line and one baseline (time, AM or PM, date), without glass; it gives way to a selection's bar and to a window. Bottom right stands what tells you something: the widgets, 8 points apart, the map in the corner and then the music. A widget is a glass capsule at rest (radius 18) and a card (radius 20) while the pointer is on it: opens after 80 ms, closes after 250 ms, on one spring (`panelOpen`; Reduce Motion: at once). It grows up and to the left, its parts keep their order, and the widgets at its left move along in the same frame. What stands over the shelf (the mini player) clears the highest open card. A new widget is one more view in `widgets`; it sets its own size and calls `layoutShelf`.

**What plays.** The music widget, while something plays or stopped in the last 5 minutes: any page with sound, Music or Spotify. A page of posts that names no song (X) shows the post over the video that moves, who posted it and the video's own picture. Three sizes: 88 x 36, the picture, five bars of the sound and the play key, beside a window in the middle or with a selection's bar; up to 266 x 36 with the title and the artist on the open canvas; 321 x 124 under the pointer. The card's lower line is the small bar's, larger: cover 40, title 15 semibold, artist, and the play key at the right end, where the pointer found it. Over it the song's line, 229 x 36, between the key for the track before (at the song's start) and the one for the next (at its end), with the time played and the time left under its ends when the player says them. Paused, or after 1.2 s without sound, the equalizer goes flat into a line 4 points thin at the same place: the card's size never changes. The card takes a breath of the cover's colour from behind the cover. The picture is the video's or a web app's cover, cut from the window's own picture, else the app's icon. The page says about where a cover lies, its box can be points off: the cover is the square there whose sides stand out from calm ground (`coverBox`): macOS gives album covers only to its own programs. One line of words stands in the middle of the glass, measured on its capitals. The bars are the real sound, 60 Hz to 7.5 kHz; paused, hidden, under Reduce Motion or in Low Power Mode nothing is heard or drawn. A click on the small bar goes to the window.

**Several players.** The card has an item for each, at most four, in an order that stands: one is open (124 high), the others are rows (46). A click on a row opens it where it stands and the open one becomes a row where it stands, so the card keeps its height; a click on the open one makes it a row too, another opens it again. Cover, words and play key travel between the two sizes on `panelOpen` (no bounce; a click in the middle goes on from what is on the screen; Reduce Motion: a fade), and the line with its times dissolves in 120 ms. The cover of any item is the way to its window (a tooltip, the right click and VoiceOver say so); with one player the whole card is. The one you opened stays the bar's until it stops and another plays. Under the pointer an item gets the ink at 0.06, pressed 0.10.

**Looks.** One sound, eight pictures of it in the card and four in the small bar. Mirror (the default): 44 round bars from the middle. Lamps: 33 columns of nine round lamps that go on and off one by one, the ones that are off in the ink at 0.12; the loudest of each stays lit and comes down lamp by lamp, as Winamp's. Scope: the sound's own line, held at its first rise. Ribbons (low, middle and high notes), Hills, Ridges (seven lines, the last 0.6 s behind the line of now; what a nearer one hides is not drawn), Halftone (dots on a printed picture's screen that swell from the middle line), Beads. Small: Bars; Halo, a ring around the cover; Tide, the glass fills with two waves under the words; Record, the cover turns 33 times a minute and lifts on the beat. Only Bars takes a place of its own (88 points, the others 72). Colours: the cover's two strongest hues, lifted to 4.5:1 on the glass (the default), or a fixed set. When the player says where the song is, the part played is in colour and the rest dim: a web app's slider, Spotify's message, and in Music from the second song on. Settings shows every look in its colours; it plays while you point at it. A right click on the bar has the same choices. A change dissolves in 180 ms (Reduce Motion: at once).

**Over a page.** The toolbar, the map and this bar stand on their own colour at 0.72 while a window lies under them: white icons on glass over a white page could not be read.

**Accessibility.** VoiceOver sees each window on the canvas as a button of kind "window", named as its strip; press goes there. The toolbar buttons, the map (a group with its fit-all button), switcher rows, toasts and state cards are elements with labels. With Full Keyboard Access, Tab reaches every button; Return presses a toast's action and the first-run card's Done.

## 9. App states

| State | Text | Control | Timeout |
| --- | --- | --- | --- |
| First run | "Your Chrome windows, on one canvas." "Two permissions, both in System Settings. Nothing leaves this Mac." Over them the app icon, 64 pt. Rows (each with its System Settings symbol, 16 pt in a 32 pt square, ink 0.08; the square, the text and the button or check on one middle line; 32 of air on every side): "Screen Recording shows your windows live." "Accessibility lets you click and type in them." | "Open System Settings" per row (`Privacy_ScreenCapture`, `Privacy_Accessibility`); "Done" only on the card opened from Settings, from its first moment; the other goes by itself | checks every 1 s; check mark when granted. No hidden display and no full screen before both are in: System Settings must open where you see it |
| Needs reopen | "Screen Recording is allowed. Chukki shows your windows live after it reopens." | "Reopen Chukki" | none |
| Chrome not running | "Chrome isn't open. Your windows appear here when it starts." | "Open Chrome" | 10 s: "Chrome didn't start. Check that Google Chrome is in Applications." |
| Chrome not installed | "Google Chrome isn't installed." | "Get Chrome" | none |
| Hidden display failed | "Chukki couldn't start." "Your windows are safe in Chrome. Reopen to try again." | "Reopen Chukki" | one retry after 2 s |
| Zero windows | a placeholder tile with its shadow; "No Chrome windows yet." "Double-click anywhere to open one." | "New Window" | none |
| Launch | saved tiles restore on frame 0 at their exact saved size, scale, colour, stack/split layout, and strip metadata (`places`, `titles`, `colours`, `stacks`, `splits`, `launchMeta`) with a unified `160 ms` ease-out reveal (`1 ms` under Reduce Motion) and the Preparing look (section 4) until each is live. At the foot of the canvas, in the middle, 28 pt up, the launch pill (`LaunchPill.swift`): a 16 pt ring that turns, "Waking your windows" and "2 of 5", counted from the windows in view. The ring fills as they come and closes into a tick; 0.9 s later the pill sinks. It takes no clicks; clicking any waking window prioritizes it first | click to prioritize | 8 s: "No longer open", fades after 2 s; the pill 14 s at most |
| Stream stopped | section 4 | click | 2 s retry |

Every card but first run: a ghost window (280 pt wide, placeholder fill, shadow) with the state's symbol (28 pt, 0.58: `plus`, `power`, `arrow.down.circle`, `arrow.clockwise`, `exclamationmark.triangle`), 28 pt, title, 6, body, 20, the button, which is the default (accent; Return presses it). It comes as the toast does; one card in place of another swaps with no motion.

Toast: above the toolbar, glass, 6 s (10 s with a button), newest wins. A cross at its end dismisses it, also over a window. Its action is a capsule (24 pt) of the accent's fill with white text, darker by 0.10 under the pointer and 0.16 pressed. "Chrome didn't open a new window." with "Try Again" (Return).

## 10. Optimistic rules

| Action | First frame | Waits for | Chrome says no |
| --- | --- | --- | --- |
| New window | placeholder, flight | window, picture | shake, close, toast (12 s) |
| Close | `tile.close` (browser windows with 2+ or unverified tabs show a glass confirmation sheet first when `confirmCloseMultiTab` is on; single-tab windows and standalone web apps close immediately) | window gone, 1.5 s | tile returns, focused; "The browser is asking before it closes this window." |
| Jump | flight, ring | focus | 0.9 s, asked twice: "Keys did not reach that window. Click it once." |
| Move, stack, rename, colour, theme | full result | nothing | none |

Late answers to old requests are dropped.

## 11. Copy deck (menus in title case, messages in sentence case)

- **Chukki:** About Chukki; Settings… ⌘,; Hide Chukki ⌘H; Hide Others ⌥⌘H; Show All; Quit Chukki ⌘Q.
- **File:** New Window ⌘N; New Incognito Window ⇧⌘N; Close Window.
- **Edit:** Undo Move / Undo Arrange ⌘Z; Redo ⇧⌘Z; Rename Window…; Colour.
- **View:** Go to Window… ⌃⌥K; Back ⌃⌥[; Forward ⌃⌥]; All Windows ⌥Tab; Zoom In ⌘=; Zoom Out ⌘-; Fit This Window ⌘0; Show Grid ⌘'; Snap to Grid; Alignment Guides; Enter Full Screen ⌃⌘F.
- **Arrange:** Grid ⌃⌥G; By Profile ⌃⌥P; Around This Window ⌃⌥F; By Last Use ⌃⌥T; Fill Screen ⌃⌥R; Fan Out Stack ⌃⌥S; Stack With (the window with the keyboard); Take Out of Stack; Unstack.
- **Window:** Minimize ⌘M; Zoom; Window Size; Hide Contents / Show Contents ⌃⌥H; Move Out of Chukki; Bring Back Window; each window with ⌃⌥1 to 9.
- **Help:** Keyboard Shortcuts ⌃⌥/ (works also while Chrome has the keyboard; ⌘? is a second way while Chukki is in front); Interactive Tour… (5-chapter walkthrough in `Onboarding.swift`; while it is open the four-finger tap, pinch, scroll and every ⌃⌥ key act on its own small desk, never on your windows).
- **Tooltips** (with key): New window, All windows, Arrange, Go to a window, Keyboard shortcuts, Settings, Close window, Fit all windows.
- **Map:** "4 windows", "1 window".
- **Terms:** "window" for what lies on the canvas (never "tile"); "stack" (never "pile"). "Go to" for reaching a window by key or name. Gesture rows: Pan (Scroll, Option-drag), Select Several (Drag canvas), Zoom, Go to a Window (Click name), Work in a Window, New Window Here, Rename (Double-click name), Move Window (Drag name), No Snapping, Stack, Tear Off (Option-drag name).

## 12. Delight

1. First tile ever: an accent ring scales 1 to 1.15 and fades out, 500 ms.
2. Pile forms: staggered gather, badge pop (0.25, 0.8), one haptic tick.
3. Fan out: cards deal from the pile, rotation to 0.
4. A permission is seen on the first-run card: its check mark pops in (0.25, 0.8, from scale 0.8). Reduce Motion: the fade alone.
5. Theme change (the pour): the new background opens as a circle from the swatch you clicked (else the middle) to the farthest corner, 360 ms ease-out, on the background only; the new grid fades in at 60%. Reduce Motion: the crossfade.
6. New window: no added shape at the double-click (or New Window Here); the placeholder comes at the free spot nearest it.
7. Ripple (setting `ripple`): a click on the empty canvas moves the mesh itself, no added shape. The mesh within 180 points of the click (the grid) is cut into 12 rings of 15 points. Each ring goes out from the click by up to 10 points, never by more than 10% of its own radius (so the most is about 6 points, 75 points out, and 0 at the last ring), and back past rest by 35% of that: 420 ms, ease-in-out out and back, ease-out to rest, 16 ms after the ring inside it. A wave at 940 points a second, 0.6 s in all. Render-server animations only, each ring drawn once; it ends at once when the view moves, the window's size changes, a theme comes on. Void and a grid set to Off have no mesh and no ripple, and the setting is greyed there. In Halftone there is no ripple: the click moves the light there (`halftoneAt`), the picture is made again off the main thread and spreads from the click as one circle in 450 ms. A click during a spread starts its own circle at once, over the one that runs; both end on the last picture. Motion off: no ripple and no circle, the light is at its new place at once.

## One window: near full and focus

Two views of one window, always the same two. The size of Chrome's window changes only between them.

| Part | Near full | Focus |
| --- | --- | --- |
| In | click on the title or its Near Full mark, a four-finger tap on the window, Command-0, Option-Tab, Control-Option-number, a pinch in | the mark with two arrows on the title, Control-Option-Return, the window's menu |
| Space | 100% (on a larger screen that is not Retina: as large as fits), the title above it, 12 points of canvas around; soft blurred backdrop when a neighbor peeks in (`focusBackdrop`) | edge to edge, no title, black behind it |
| Title | on its strip | 0.25 s stationary at the top edge (0.22 s on the grabber): unified bar with Exit focus, title menu, compact Now Playing toggle (when music plays), overflow `⋯`, and close. Goes back 28 pt below, sideways off the bar below the top 4 pt rim, on a press in the page, or after 0.6 s |
| Toolbar and map | on the canvas around it | no bottom-edge reveal (`bottomEdgeDwell = 0`); bottom edge belongs 100% to the macOS Dock |
| Out | scroll on the canvas, Option-Tab, a pinch out, four-finger tap | "Exit focus" on the title or Control-Option-Return (back to near full), a drag of a corner, and every way out of near full |
| Window size | its own | the screen's shape, no larger than your fastest screen; its own comes back on every way out |

Rules for both:

- The pointer goes at the speed of the hand, at any zoom of the window it is in: the real one is on the full-size window, so `Pace` (Hand.swift) adds the rest of each move.
- The pointer you see moves only when the hand moves it. No jump at a click from far, at a landing, or on the way out.
- At any zoom a click in a window is a click in its page, and the view stays. Only its title, a key, the map, the focus mark and a pinch go to it. With Settings > Canvas > "A click opens the window in focus" on (off by default) any click in a window or on its title opens it in focus; the page gets the click first, and a drag in a page is none.
- The last 4 points of a window's edge, 8 points outside it and 12 of its corners are the canvas's. A drag there scales the tile, 10% to 200%. Chrome's own resize border is never reached.
- A drag of the browser's own header moves the window on the canvas, exactly as a drag of its name strip: guides, Stack, Split or Swap, Command for no snapping, Option to take it out of a stack, Undo. What counts is that the browser's window goes with the hand, so a tab drag among other tabs and a text selection stay the browser's; the only tab of a window is that window. After 4 points the browser gets its mouse-up, its window goes back to its place unseen, and the pointer goes on where you see it. On release the window is still yours: the next move goes back in. Not in focus or an open split, where nothing moves, and with positions locked the lock says so.
- A scroll is the page's; the canvas does not move while a window is locked.
- Focus stays while you go from window to window by key, and after the overview when you come back by Option-Tab.
- Another app's panel that opens on the hidden display (a clipboard shelf, a launcher) comes to your screen at once, at the same place there, no wider than it.
- The live windows sit side by side on one hidden display, each in the bottom-right corner of its part. At the last part's right edge Chrome flips its menus as on a real screen. A menu that opens past any other window's right edge shows over the canvas; where your screen ends there, the view moves aside as far as it must and goes back when the menu closes.
- The lid closes: the hidden display goes before it is shut, and the windows keep their last picture. The browsers are hidden meanwhile, so no window shows on the desktop, and the canvas is in front again if it was. About 3 s after you open the lid they are live again at their places. If the screen is still locked macOS moves no window: the browsers stay hidden, and the windows go to their places as you unlock.
- The lid is shut and you work on another screen: Chukki rests. There is no hidden display behind a shut lid, so the browsers show on that screen as plain windows and the tiles keep their last pictures. When you open the lid the windows go back to their places.
- On a screen larger than the fastest one, for which the hidden display is made, a window in focus, near full or in a split is shown larger and fills it (`reach`): on a 4K screen beside a 1728 pt MacBook a page of 1728x972 at 222%. The page gets no more room, and the hidden display stays as it is. A window's picture has 2 pixels a point, so near full and your pinch go past 100% only on a screen that is not Retina; focus fills any, 250% at most, and less on a screen that stands upright, where a page keeps 1006 points for two halves of a split. All windows and Fill Screen stay at 100% at most. A window in view fills the canvas again when that goes to another screen or into full screen.
- There is one canvas, on the screen you put it on, also at the next start. Is that screen not there, it starts on the fastest one; a screen you unplug is not forgotten, so back at your desk a start goes there again. On a larger screen every window and every closed split keeps its size and place, and there is more room around them; on a smaller one only what is larger than the screen gets smaller. Another screen is a desktop like any other; the windows of the canvas are never on it while the lid is open.
- A quit takes the app off the screen and Chrome's windows home at once; the hidden display ends 2.6 s after that, and the process 2.6 s later (about 6 s). Opened again in that time, the same process comes back with its canvas.
- A start shows each window where it was and as big as it was, however close you set them.
- The handle of a stack stands on the bottom edge of its top card, and above the bars when they would cover it.
- Each player has its own row with its own bars and its own stop and play. Stop, play and next press the page's own button, so they reach that player and no other. Whether it plays is what that button says, not the speaker mark in its title, which Chrome leaves standing. Pages of one browser share one sound, so their bars move alike.
- Closing the window that fills the view goes to all windows, never to an empty canvas.
- All windows goes back to the view you went in from: Magic Fit's 100%, or your own zoom. It moves as far as a window is cut, and takes another zoom only when the windows do not fit at yours. One window alone, seen near full: 60%, so the tap always moves. Otherwise only your hand, an arrangement or Fit changes the zoom.
- Moved out to the desktop, a window leaves its mark on the canvas at its spot; a click there, Bring Back Window in the menus and the Dock's menu, or ⌃⌥B in the window itself brings it back to that spot. The cross in the mark's top right corner takes only the mark away: the window stays out, and the other ways still bring it back.
- A picture is cut to its tile's shape, never stretched, always from the whole picture. While another window lands on a tile's place on the hidden display, the tile keeps its last picture.
- Chrome's small window of a page (Google Meet's) shows on the canvas over any window; a click in it is a click in the real one.
- Another app's drag (a screenshot's picture) passes over a window and goes in only where it rests for 0.15 s. From there it comes out at the window's edge and the screen's, so it can go on to another app or desktop.
- A page's full screen (a video's f) fills your screen, and the view goes to it as in focus. The video's last picture grows from its place in the page to its place on the screen (340 ms, curve 0.32 0.72 0 1) while black comes round it (160 ms), and turns into the moving video when that plays at its full size (250 ms), so no old or stretched picture shows. With no video found it is black alone. On the way out the film goes back the same way. The first time takes about 3 s, because the hidden display gets one window wide under the page: after 0.5 s the film dims to 40% with "Opening full screen…" (13 medium, white 0.92) over a 160 x 2 pt line that fills in the time it takes. The next times take about 0.4 s, with the still picture alone; the line comes only after 1.5 s. It never stays longer than 9 s. Reduce Motion or Animations off: no growing, only the change. Until a minute after the last one only the window you work in is live; then a wide display takes over, once nobody has touched the Mac for 10 s and no video plays in sight; a split you ask for, or a change of Live windows in Settings, ends that wait, and a toast says the second live window is coming. That change holds every screen for a moment, and under your hand it stopped a swipe between desktops. Escape, or any way out of focus, ends it: the window gets its own size and place back. The canvas's own full screen never changes while a page is in full screen; if Chrome keeps it, a toast says so. Within 2.6 s of another display change it waits for the rest of that time, with a toast; a quit does not wait.
- With the title out the page's tabs beside it stay the page's. One more move up goes to the Mac's menu bar.
- Nothing pops: what comes or goes fades and moves from what you see now, and can turn round half way. The clock is part of the zoom. Not blended, on purpose: the switcher (keys, many times a day) and a window's new page layout over 10% (a stretched page looks worse).
- Reduce Motion: the same steps as fades.
