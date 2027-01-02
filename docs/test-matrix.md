# Test matrix

Chukki's features meet on one canvas, so a change in one can break another. This list has the pairs that matter. Go through the groups you touched before a release, and write the version and "ok" or what you saw in the last column of your own copy.

The column "Covered by" says what checks a case today: the start of a row's name in `tests/offscreen/*.swift` (in quotation marks), the number of a row in `tests/screen.sh`, or "by hand". A row in quotation marks can check more than the one case, or only the part of it that needs no screen. When you fix a case marked "by hand", add a row and write its name here.

A case that `DESIGN.md` says nothing about has the result its neighbours have. How to run the rows: [development.md](development.md).

## The seam, and screens

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| seam-1 | Seam in your hand x 120 Hz screen x two heavy pages | The seam is at the hand on every frame, no half is wider than its page, and a turn or a stop shows no background. | Debug Mode: "split: the seam moved ..." (steps, those without the pages, those behind your hand for a page) and `scripts/perf.py`: "seams"; "no half is ever wider than its page, ...", "it is at your hand on every frame" | 1.16.0, Spotify and X: 414 steps in 5 s, 8 ms apart, 30 behind the hand by 7 points at most, 0 without the pages |
| seam-2 | Seam in your hand x 4K screen at 60 Hz, native scale | The same, and the pages use the full height. | by hand | 1.16.0: 334 steps, 95 of 100 on the next frame, 25 points behind the hand at most; 1917 x 2130 |
| seam-3 | Seam x one half hidden | The other one follows live. | by hand | 1.16.0 ok, in the app |
| seam-4 | Out of the split while the seam still glides | Both windows get the ratio that is kept. | "left in the middle of a drag, a window gets back the size that is kept" | 1.16.0 ok, in the app |
| seam-5 | New split x page that stands still | The new layout within 0.1 s. | "a new half shows the browser's first picture at once" | 1.16.0: 70 and 76 ms |
| seam-6 | Window Size smaller x page that stands still | The same. | "the old page cut off is told from one laid out anew, with one picture" | 1.16.0: 61 and 97 ms |
| seam-7 | Closed split x start on another screen | A split larger than this screen takes its sizes, a smaller one keeps its own until you open it. It lies over no neighbour. | "a closed split larger than this screen takes its sizes", "a closed split smaller than this screen keeps its size" | |
| seam-8 | Dock icon x canvas on another desktop, Chukki in front | The canvas comes. | by hand | |
| seam-9 | Click on the handle x two heavy pages | The seam goes to the next ratio with a step on every frame, no leap and no stretched page. | "on its way by itself it waits for the page that grows, ...", "a picture never fades into the next by itself ..." | 1.16.0, Spotify and X: 95 of 100 steps 8 ms apart, 0 without the pages; 17 ms at 60 Hz |
| seam-10 | The bar's menu is open x the pointer rests on it | The bar, the names and the handle stay. | "the split's bar stays while its menu is open in ..." | 1.16.0 ok, in the app after 4 s |

## Ways in and out

State x the way you go. The size of the real window changes only between near full and focus.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| ways-1 | Overview x click on a name | The view flies to the window, near full, and it has the keyboard. | S03 | |
| ways-2 | Overview x click in a page | The click is the page's and the view stays. | F38, X16 | |
| ways-3 | Overview x four-finger tap on a window | The window under the pointer comes near full; again goes back to the same view. | "into a window and out: the same view", F35 | |
| ways-4 | Overview x Option-Tab with no window under the pointer | All windows, and again back to the window you worked in. | "with none under the pointer it goes to no window", K06 | |
| ways-5 | Near full x focus mark | The window fills the screen, black behind it, no name. | S02 | 1.16.0 ok, in the app |
| ways-6 | Near full x click on the margin | The window stays yours. | "Near-Full margin click keeps focus and high-angle lid-fall ..." | |
| ways-7 | Focus x Control-Option-Return | Back to near full, the window has its own size. | "Return again leaves focus" | 1.16.0 ok, in the app |
| ways-8 | Focus x number key of another window | Focus stays, the other window fills the screen. | "Focus Mode switch preserves original zoomed/panned Overview ..." | |
| ways-9 | Focus x drag of a corner | Focus ends and the window gets its own size when you let go. | by hand | |
| ways-10 | Focus x rename | Focus ends first and the field opens in sight. | E31 | |
| ways-11 | Open split x four-finger tap | One split again at its place, and the view from before. | "Split Focus exit via performOverview returns to exact ..." | |
| ways-12 | Open split x Command-scroll or pinch | The split closes and the view follows the hand with no jump. | "Command-scroll out of Split on 2560x1440 stays continuous without ..." | |
| ways-13 | Open split x number key of a third window | The split is whole on the canvas, the view goes to the third window. | "jump clears active splitPair and splitSeam cleanly" | |
| ways-14 | Open split x scroll beside a page | Nothing moves. | "a scroll moves nothing in an open split" | |
| ways-15 | Closed stack x click on the handle | The cards lie apart, in the view, none over another. | "a press on the handle opens the stack", S14 | |
| ways-16 | Open stack x press outside | It closes into the spot you opened it from, each card at its size. | "a press outside closes it" | |
| ways-17 | Open stack x click in a card | You work in the card and the stack stays open. | by hand | |
| ways-18 | Open stack x focus mark of a card | The stack closes and the card fills the screen; out again shows the canvas. | "stacked narrow card enters focus cleanly with fan closed" | |
| ways-19 | View locked x number key | The view goes to the window and back to the locked view. | "locked Pan+Zoom still lets explicit jump focus a tile" | |

## Drag, drop and resize

What you hold x what lies under it, and what stops you.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| drag-1 | Window x window, middle | Split: each window on the side it was on, both at half size. | "the middle picks Split, its frame with the seam round the window" | 1.16.0 ok, in the app |
| drag-2 | Window x window, right third | Swap: each has the other's place; a second swap puts both back. | "Swap: each has the other's place and size, no stack, the same view" | |
| drag-3 | Window x half of a split | Stack and Swap only; Swap takes the place of that half. | "a window over a split ..." | |
| drag-4 | Window x window with Command held | No choice shows, it lies where you put it. | "Command held: no offer" | |
| drag-5 | Window x window with Arrange locked | No choice shows. | "a locked layout offers nothing" | |
| drag-6 | Window x positions locked | It gives a little, springs back, and a toast names the part. | K01 | |
| drag-7 | Closed split x empty canvas | Both halves move as one. | "dragged by either half, both go" | |
| drag-8 | Half of a split x Option-drag | Past 64 points the split ends and both windows get their own size. | "a half pulled out ends it" | |
| drag-9 | Card of an open stack x drag under 64 points | It goes back to its place in the stack. | by hand | |
| drag-10 | Card of an open stack x drag past 64 points | It lifts, the stack closes, and the card takes its own size. | S13 | |
| drag-11 | Selection x drag of one of them | All selected windows move, and nothing stacks. | C37 | |
| drag-12 | Header of the browser x drag | The tile moves, and the browser's own window stays in its place. | "the window goes with the hand: a header drag" | |
| drag-13 | Drag x Escape | Nothing is dropped, and the window goes back to where you took it. | "Escape in a drag drops nothing and puts the window back" | 1.16.0 ok, in the app |
| drag-14 | Selection box x Escape | The box goes, and the next movement does not pan. | "a cancelled Split seam drag returns to the committed ratio ..." | |
| drag-15 | Side of a window x drag | The real window gets the size of the outline, the other side stays put. | R27 | |
| drag-16 | Corner of a closed split x drag | Both halves scale together; Undo brings the size back. | "Split pair 4-corner/3-edge lockstep resize and Undo" | |
| drag-17 | Side of a card in an open stack x drag | The window gets the real size, and the others make room. | by hand | |

## Menu of a window

Each line x the state the window is in.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| menu-1 | Rename x zoomed out | The view goes to the window, then the field opens with the keyboard. | K04 | |
| menu-2 | Window Size x near full | The window takes the size and the view fits it. | "Sizes.sized refits Near-Full camera when resizing Desktop to ..." | 1.16.0 ok, in the app |
| menu-3 | Window Size x focus | Focus ends at that size. | by hand | |
| menu-4 | Stack With x open split | The split closes and the stack forms. | "Stack With in an open split closes it" | |
| menu-5 | Take Out of Stack x three cards | The card goes to the free spot at the right, the others stay. | "a stack of three offers Take Out, Unstack and Whole Stack" | |
| menu-6 | Separate x split | Each window has the size and the scale it had before. | "Unstack gives two windows and their own sizes" | |
| menu-7 | Hide Contents x whole stack | All cards get hidden; again shows all. | "Whole Stack hides all its cards" | |
| menu-8 | Move Out x both halves of a split | Both windows are on the desktop at their own sizes. | "both halves moved out have their own sizes" | |
| menu-9 | Move Out x focus | The canvas shows all windows, none of them in focus. | "outFrame clamps oversized homes, markOut layers below fan shade, ..." | |
| menu-10 | Close Window x window that fills the view | The view goes to all windows, never to an empty canvas. | C24 | |
| menu-11 | Close Window x page that asks before it closes | The tile comes back with the keyboard and a toast says why. | Y08 | |
| menu-12 | Record x another window is being recorded | The running recording stops and its card comes. | by hand | |

## Seam, toolbar and menu bar

Each control x what is open when you press it.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| bar-1 | Seam x drag | Both halves follow the hand, and the ratio is kept. | "the seam goes with the hand, one half grows as the other shrinks" | 1.16.0 ok, in the app |
| bar-2 | Seam x drag, then Command-Tab | The seam goes back to the ratio the windows have. | "a cancelled Split seam drag returns to the committed ratio ..." | |
| bar-3 | Seam menu x Hide Left | Only the left window is hidden, the split stays open. | "the left eye hides the left window alone, the split stays open" | 1.16.0 ok, in the app |
| bar-4 | Seam menu x Close Left | The other window gets its own size back. | "a half that closes leaves the other at its scale" | |
| bar-5 | Seam menu x one half hidden | Wipe Compare is grey. | "Interactions P1-7: tileMenu hides Wipe Compare on concealed Split ..." | |
| bar-6 | Magic Fit x open split | The split closes and lies in the layout as one. | "arrange clears active splitPair and splitSeam cleanly" | |
| bar-7 | Magic Fit x locked | Nothing moves, and the toast offers Unlock. | H01 | 1.16.0 ok, in the app |
| bar-8 | Fit All x focus | Focus ends and all windows show. | "Interactions P1-4: fitAll() exits Focus Mode (solid off) and ..." | |
| bar-9 | Hot key x window in your hand | The key is not taken. | B13 | |
| bar-10 | Menu key (Command-Z, Command-N, Command-0) x window in your hand | The key is not taken. | "no menu key acts during a drag" | |
| bar-11 | Toolbar x pointer in a window that covers it | It fades out, and a click there is the page's. | B53 | |

## Undo and Redo

Each action x what happened since. One action is one step.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| undo-1 | Move x nothing since | The window is back; Redo moves it again. | S07 | |
| undo-2 | Any layout x nothing since | Every window is back at its place and scale. | "and undo puts every window back", U05 | 1.16.0 ok, in the app |
| undo-3 | Split x nothing since | Both windows have the place and size from before. | "and Undo to the start leaves every window where it was" | 1.16.0 ok, in the app |
| undo-4 | Swap Sides x closed split | It is turned back. | "and Undo turns it back" | |
| undo-5 | Size by a side x nothing since | The real window has the old size, its middle at the old point. | by hand | |
| undo-6 | Magic Fit x zones | The windows and the frames of the zones are back. | "Arrange and Magic Fit preserve Zone membership and Undo restores ..." | |
| undo-7 | Move x a stack opened since | The stack closes first, then the window goes back. | by hand | |
| undo-8 | Scene x a stack opened since | The stack closes first, then all is as before the scene. | "Undo of a scene closes an open stack first" | |
| undo-9 | Smart Rules x a split opened since | The split closes first, then the stacks are as before. | "Undo of Smart Rules closes an open stack first" | |
| undo-10 | Separate x one of the two closed since | The one left keeps its size. | "Undo of Separate with one window gone asks nothing of the other" | |

## Scenes, zones and the working view

What a saved layout holds x what the canvas holds now.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| scene-1 | Scene x closed split | It comes back as a split, each window on its side. | "a scene puts a split back as a split, each window on its side" | |
| scene-2 | Scene x stack of three | The same card is on top. | "a scene keeps the order of a stack, the top card on top" | |
| scene-3 | Scene x zones, same run | The zones are back with their names and frames. | by hand | |
| scene-4 | Scene x zones, after a restart | The same. | "a scene keeps its zones over a restart" | |
| scene-5 | Scene x private window | No word of its title and no address is in the saved file. | "a scene keeps no word of a private page" | |
| scene-6 | Scene saved in focus or an open stack | What is kept is the view of the canvas. | "Scenes save overview geometry from Focus/Fan, adapt off-screen ..." | |
| scene-7 | Scene x locked layout | Nothing moves, and the toast names the part. | by hand | |
| scene-8 | Park x private and hidden windows | They stay open and are not saved. | "parkableTiles strictly skips Private/Incognito and Concealed windows" | |
| scene-9 | Wake x split and stack | Each window goes back to its place, stack and split. | "applyPendingWakeIfNeeded restores exact coordinates, custom name, ..." | |
| scene-10 | Zone x drag of its header | All windows in it go along. | "CanvasZone renders flat behind tiles (0 blur in world) and moves ..." | |
| scene-11 | Zone x positions locked | It does not move. | "Interactions P1-1/P1-2/P1-3: Zone never steals Stack opener clicks ..." | |
| scene-12 | Zone x focus, split, page in full screen | No frame shows, and no click lands on one. | "CanvasZones hide layers and suppress clicks/context-menus/VO in ..." | |

## Hide Contents

No readable picture and no title is left, whatever the window does.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| hide-1 | Hidden x near full by key | The glass shows near full, and no key goes in. | "the pointer does not go in" | |
| hide-2 | Hidden x focus key | It comes near full, still hidden. | by hand | |
| hide-3 | Hidden x card of a stack | The glass has the size of the card. | "a card of a stack keeps its frost at its size" | |
| hide-4 | Hidden x open split | The glass stays on its half at each ratio. | "State x Mode: Both-hidden & 1-hidden Split Focus keep frost 1:1 ..." | 1.16.0 ok, in the app |
| hide-5 | Hidden x screenshot, text copy | Refused, with a toast. | by hand | |
| hide-6 | Hidden x running recording | No frame of the page after that is in the film. | by hand | |
| hide-7 | Hidden x live cutout | The cutout goes and comes back with the window. | "page cutout normalizes y-down crops ..." | |
| hide-8 | Hidden x small video | The small video goes. | by hand | |
| hide-9 | Hidden x restart of Chukki | Hidden from the first frame. | "a window hidden in the last run is hidden from the first frame, ..." | |
| hide-10 | Hidden x page in full screen | A toast says it cannot be hidden now. | "toggleZoneConceal rejects before mutating when member is in Page Full" | |
| hide-11 | Zone that hides for a share x share starts and ends | Its windows hide, and only those come back. | "zone auto-hide reveals only share-hidden tiles and keeps manually ..." | |
| hide-12 | Zone hidden by hand, one window shown again x share starts | That window hides too. | "a window you showed in a hidden zone is hidden for a share" | |
| hide-13 | Zone hidden for a share x a window is dropped into it | To be decided: hide it, or leave it as dropped. | by hand | |

## Cutouts, small video, capture and music

Things that float over the canvas x what lies below.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| float-1 | Cutout x source closes | The cutout goes. | "pageCutout: crop hides all floating cutouts, survives sync, ..." | |
| float-2 | Cutout x restart, its browser not open yet | It is kept and comes when the window comes. | "a change to one cutout keeps the one whose window is not open" | |
| float-3 | Cutout x Zen Mode or a page in full screen | All cutouts go and come back. | "incognito capture title and PageCutout never persist private ..." | |
| float-4 | Crop in progress x pinch or jump | The crop is cancelled. | "CutoutCropOverlay cancels immediately on glide/zoom or Focus ..." | |
| float-5 | Small video x its window comes into view | The small video goes. | P01 | |
| float-6 | Picture in picture of the browser x full screen canvas | It shows on the canvas, and a click in it is real. | C22 | |
| float-7 | Recording x focus and back | One film, no stop. | by hand | |
| float-8 | Recording x the window closes or moves out | The film ends, and its card comes. | by hand | |
| float-9 | Playing bar x its window closes | The bar goes. | C25 | |

## Switcher, Peek and panels

Panel open x the other thing happens. One panel at a time.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| panel-1 | Switcher x scroll and pinch | The view stays. | "the switcher is open: the view stays", X36 | |
| panel-2 | Switcher x its selected window closes | The row goes, and Return goes to a window that is there. | "Switcher live refresh preserves existing row order and selected item" | |
| panel-3 | Switcher x Escape in a window | The keyboard is back in the window. | K17 | |
| panel-4 | Switcher opened in an open split, Option-Return | The chosen window and the active one become a split. | "Switcher openInSplit opens active + selected windows side-by-side ..." | |
| panel-5 | Quick Peek x its window closes | The peek goes. | by hand | |
| panel-6 | Tabs drawer x its window closes or is hidden | The drawer closes. | "TabDrawer blocks concealed tiles ..." | |
| panel-7 | Close sheet x the window closes by itself | The sheet goes, and no other window closes. | by hand | |
| panel-8 | Wipe Compare x a modal opens | The comparison closes first. | "Interactions P1-6 & WorkingScope keyboard exits ..." | |
| panel-9 | Scenes panel x open stack | Restoring closes the stack first. | by hand | |

## macOS around the canvas

System gesture or panel x what you do in Chukki.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| mac-1 | Space swipe x window in focus | No old picture on the way back; the pointer is yours. | by hand | 1.16.0 ok, in the app |
| mac-2 | Space swipe x running small video or music | Sound goes on, and no frame is drawn meanwhile. | by hand | |
| mac-3 | Space swipe x window in your hand | The drag ends where the finger lifts, and no key is blocked after. | by hand | |
| mac-4 | Mission Control x live page | The picture stays whole while the windows shrink. | "Mission Control Exposé frames never leak through 5-of-7 unread ..." | 1.16.0 ok, in the app |
| mac-5 | Command-Shift-4 x pointer in a window | The cross shows over the canvas, and the shot is what you see. | F20 | |
| mac-6 | Command-Shift-5 x focus | Its bar can be used, and after it the window is yours again. | by hand | |
| mac-7 | Screenshot's small picture x drag over a window | It passes, and goes in only after a rest of 0.15 s. | C26, C27 | |
| mac-8 | Escape x screenshot cancelled | The pointer goes back into the window. | "clearShotGuardOnEscape clears active guard on Escape when keys ..." | |
| mac-9 | Notification over the window you work in | Its buttons take the click, and the page keeps its place. | by hand | 1.16.0 ok, in the app |
| mac-10 | Menu bar comes down x full screen canvas | The bars move below it. | "fullScreenMenuReveal shifts top chrome below revealed titlebar ..." | |
| mac-11 | Dock comes up x window near full | It takes the bottom edge; a click in it goes to that app. | by hand | |
| mac-12 | Hot corner x fast pointer | The corner acts, and the pointer is not lost on the hidden display. | by hand | |
| mac-13 | Browser brought to the front while the canvas is on another Space | The canvas comes back, and no key goes to a window you do not see. | B01 | |
| mac-14 | Command-Tab x pointer in a window | Away at once; back, the window has the keyboard. | F21 | |
| mac-15 | Command-H and back | The canvas is as it was, all windows live. | R25 | |
| mac-16 | Command-H in a page | Chukki brings the browser's windows back. | by hand | |
| mac-17 | Command-Space x pointer in a window | The launcher opens on your screen and has the keyboard. | F22 | |
| mac-18 | Command-M in a page | The tile says minimized, and a click brings it back. | Y09 | |
| mac-19 | Stage Manager turned on | A toast offers to turn it off, and the windows are sharp again. | B41 | |
| mac-20 | Stop sharing in the menu bar | Each tile says how to make it live, and a click does it. | E14 | |

## Sleep, lid, lock and displays

Read "Hidden displays can freeze the Mac" in development.md first. Ask the person at the Mac before each of these.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| power-1 | Sleep and wake x overview | All windows are live again at their places. | by hand | |
| power-2 | Sleep and wake x open split | Both halves are live, or the split is closed with its windows whole. | "MTDevice sleep/wake recovery restarts on locked didWake ..." | |
| power-3 | Screen lock and unlock x focus | The window is in focus and live; no browser window shows meanwhile. | "at the unlock its window is sent to its place at once" | |
| power-4 | Lid shut x no other screen | The hidden display goes first, and the tiles keep their pictures. | "a shut lid and no other screen: the browsers stay hidden" | |
| power-5 | Lid shut x other screen | No hidden display; the browsers show there until the lid opens. | "shut with another screen on: they show there, the tiles keep ..." | |
| power-6 | Lid shut x page in full screen | The page is out, and no black stays. | "cleanupInterruptedPageFull restores overview/stack/focus origins ..." | |
| power-7 | Lid shut x Bring Back | Refused with a toast, and the card stays. | "bringBack refuses when places are empty or lidAway without ..." | |
| power-8 | Canvas goes to a 4K screen x near full | The window fills that screen. | "moved to a 4K screen, the window in view fills that" | |
| power-9 | Canvas goes to a 4K screen x open split | The halves and the seam make up the screen. | "the halves of a split and the seam make up the screen" | |
| power-10 | Screen unplugged x focus | Focus fits the screen that is left. | by hand | |
| power-11 | Scale of the screen changed x any state | Pictures are sharp, and no window is larger than its place. | "splitPair and SplitSeamView update cleanly on ..." | |
| power-12 | Canvas window resized x open split | The halves follow, and the browsers get their size at the end. | "1-place Split Focus re-stages right half without overlap across ..." | |
| power-13 | Canvas in and out of full screen x focus | The window fills the new size. | U08 (without a window in focus) | |
| power-14 | Live windows changed in Settings x open split | After about 6 s the split is live on the new hidden display. | by hand | |
| power-15 | Canvas goes to another screen and back x any window | No browser window shows on a real screen, and a tap goes into a window at once. | by hand: run.log has no "off the stage" and no "overlaps a real screen" after "one hidden display removed" | 1.16.0 ok: windows at their new places 0.3 s after macOS moved the display |

## A page in full screen

A video's own full screen x where it began and how it ends.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| page-1 | From overview x Escape | The window is back at its size, and the view too. | "Standalone Overview pageEnd restores exact size and overview camera" | |
| page-2 | From focus x Escape | Still in focus. | "Standalone Focus Mode pageEnd preserves Focus Mode and original ..." | |
| page-3 | From an open split x Escape | The split is open again with both halves. | "Split Focus pageEnd restores Split Focus even when places.count == 1" | |
| page-4 | From an open stack x Escape | The stack is open again. | "Fanned Stack pageEnd restores fan, shade, and camera cleanly" | |
| page-5 | x Option-Tab | Out of it and to all windows; no pull back into the window. | N12 | |
| page-6 | x number key of another window | Out first, then the view goes there. | by hand | |
| page-7 | x its window closes | The canvas is back, with no black left. | "forget(t) mid-PageFull restores backdrop/shade and clears ..." | |
| page-8 | x Move Out | Out first, then the window is on the desktop. | by hand | |
| page-9 | x quit of Chukki | The page is out first, then the canvas, then the displays. | N08 | |

## Moved out

A window on the desktop and its card x the canvas.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| out-1 | Card x click | The window comes back to that spot, and the view goes to it. | C21 | |
| out-2 | Card x its cross | Only the card goes; the menus still bring the window back. | "a click on the cross: the card goes, the window stays out, and ..." | |
| out-3 | Card x focus or an open stack | It does not show and takes no click. | "solid(true) hides moved-out marks and loaders and solid(false) ..." | |
| out-4 | Bring Back x focus on another window | Focus ends, and the view goes to the window. | "bringBack cleanly exits Focus Mode and Fanned Stack before ..." | |
| out-5 | Window closed on the desktop | Its card goes. | by hand | |

## Something goes away in the middle

A browser window closes, or a browser ends, x what your hand is doing.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| gone-1 | The window in your hand closes | Nothing is dropped, and no other window moves. | "a window that closes in your hand moves no other" | |
| gone-2 | The window under it closes | The choices go, and yours lies where you let go. | "a half that closes under your hand leaves the other at its size" | |
| gone-3 | The window whose corner you pull closes | The outline and the guides go. | by hand | |
| gone-4 | The window the view flies to closes | The view goes to all windows. | by hand | |
| gone-5 | A half closes while the split opens | No black half; the other window is whole. | by hand | |
| gone-6 | A half closes in an open split | The split ends, and the other window has its own size. | "SplitFocus exits cleanly when one split tile closes" | |
| gone-7 | A half closes while you pull the seam | The split ends, and the next press is a new one. | by hand | |
| gone-8 | A card closes in an open stack | The others close the gap; one alone is no stack. | by hand | |
| gone-9 | The window of an open menu closes | The menu's lines do nothing. | by hand | |
| gone-10 | The window you rename closes | The field goes, and no name is kept. | by hand | |
| gone-11 | The browser quits with windows in a split and a stack | Both are gone and no frame is left; its next start brings them back. | by hand | |
| gone-12 | The browser crashes while the pointer is in a page | The pointer is on the canvas, and a card offers to open the browser. | by hand | |
| gone-13 | 40 windows close at once | All go, none flies back, no stream is left. | L02 | |
| gone-14 | Mouse-up that never comes | The drag ends by itself within a second. | E12 | |

## Looks and access

Setting of the Mac or of Chukki x what is on the screen.

| Id | State x action | Expected | Covered by | Result |
| --- | --- | --- | --- | --- |
| look-1 | Reduce Motion x open and close of a stack | Each is at its end by the next frame. | "the longest animation is ..." | |
| look-2 | Reduce Motion x Hide Contents | A fade. | "Reduce Motion: it fades" | |
| look-3 | Increase Contrast x focus ring | The ring is 2.5 points. | by hand | |
| look-4 | VoiceOver x each window | It is a button named as its strip; press goes there. | by hand | |
| look-5 | Tab and arrows on the canvas x open stack or panel | The keys belong to what is open. | "A11y: canHandleCanvasKey allows plain Overview keys and blocks ..." | |
