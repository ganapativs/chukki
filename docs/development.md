# Development

Run everything from the top folder.

## Build and check

You can run these at any time. They open no window and start no hidden display.

```sh
scripts/build.sh                    # compile, sign and self-check Chukki.app
tests/offscreen.sh                  # the canvas, stacks, cards, shortcuts and settings, drawn off screen (1 minute)
tests/offscreen.sh /tmp/pictures    # the same, and keep a picture of each case
ONLY=Conceal QUICK=1 tests/offscreen.sh    # one group, not optimised; runs with different groups can go side by side
xcrun swift-format format -i -r -p Sources tests
xcrun swift-format lint --strict -r -p Sources tests
```

For a quick type check:

```sh
xcrun swiftc -swift-version 5 -warnings-as-errors -import-objc-header Sources/vd.h Sources/*.swift -D HOOKS -typecheck
```

`HOOKS=1 scripts/build.sh` makes the test copy, which contains the test hooks. Don't install that one.

The build signs with your Apple Development certificate if you have one. Without it the signature is ad hoc, and macOS asks for the two permissions again after every build.

## Install your build

```sh
scripts/install-from-source.sh
```

It copies over `/Applications/Chukki.app` in place, so macOS keeps the permissions. It stops if Chukki is open. Keep a single `Chukki.app` on disk otherwise, because macOS lists every copy it has started.

## Logs and settings

```sh
tail -f ~/Library/Logs/Chukki/run.log                  # run-prev.log is the launch before
grep -E "song:|play:" ~/Library/Logs/Chukki/run.log    # what it read from a music page, and what it pressed
grep -E "quit:|open:" ~/Library/Logs/Chukki/run.log    # every step of a quit
defaults read app.chukki.mac                           # all settings
```

A test copy writes `run.log` next to its own `.app`.

## Player tests

These prove that the bar's keys work on real Chrome pages. Run them only after a change to `Song.swift`, `PlayBar.swift` or `lookMedia`. They open a separate Chrome with a new profile and quiet sound, and remove it afterwards. Chukki must be closed. There is no hidden display. Leave the Mac alone while they run: a window over the test windows stops the run, and the screen is dark for the covered half. They use the standard settings, not yours.

The test copy needs the Accessibility permission that you gave Chukki, so it must have the same signature. If your Chukki is a release, put its certificate in your keychain and set `SIGN`.

```sh
tests/players.sh                    # play, stop, next and seek on test pages (about 3 minutes)
tests/players.sh quick              # the song line and a page of posts (1 minute)
tests/players.sh real               # real sites, all playing at once (5 minutes, needs the network)
tests/players.sh mackey             # a tab behind another one, with the Mac's media key
tests/players.sh moves              # windows still go where they are told (1 minute)
KEEP=players.log tests/players.sh   # keep the app's log
```

Some rows of `real` always fail: Mixcloud has no Pause button to press, and YouTube and Vimeo don't play in an automated browser.

The website in `site/` has its own check. It needs no screen and not the app: no words on a window, nothing cut off, at nine screen sizes.

```sh
npm i --no-save playwright-core && npx playwright-core install chromium
node tests/site.mjs
```

## Screen tests

These use real clicks and keys on incognito windows that they open and close themselves. They take over the Mac, so read the next section first and run them only when nobody is using it.

```sh
tests/screen.sh --list                            # all groups and their rows
tests/screen-when-idle.sh p0focus p0feel          # some groups; without names, every P0 group
tests/quit-cycles.sh 12 "$PWD/Chukki.app"         # 12 launches and quits
```

| Variable | Meaning |
| --- | --- |
| `TEST_APP` | The test copy to run. Default: `Chukki.app` here |
| `TEST_OUT` | Where results, logs and pictures go. `all.txt` has every PASS and FAIL |
| `IDLE_SECONDS` | How long the Mac must be idle before a run starts. Default: 120 |
| `RUN_NOW=1` | Don't wait for a call or recording to end |

A running test copy reads commands from a file called `settings.request` next to it, for example `do=shot` or `do=scroll 0 -8 4`. `Sources/WebTest.swift` has the full list.

Afterwards, remove the test copy from macOS's list of apps:

```sh
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/Chukki.app"
```

## Hidden displays can freeze the Mac

Removing a hidden display at the same moment as another display change can stop macOS's WindowServer. Every open app closes when that happens.

- Make one change at a time. A full-screen change, a new display, a display of another size and a removed display must be at least 2.6 seconds apart. `DisplayGate.whenQuiet`, `Quit.swift`, `setLive` and `narrowStage` take care of this.
- Never remove a hidden display once the lid is shut: macOS is in its own display change then. `Lid.swift` watches the lid's angle and removes it before.
- Use one launch and one quit for a whole test run.
- Compare `pgrep -x WindowServer` before and after. If the number changed, WindowServer restarted: stop.
- Never use `kill -9` on Chukki. All its displays would go at once.

This is also why a quit takes time. The window and the Dock icon go at once and Chrome's windows go home, but the process stays for about 6 seconds to remove its hidden display. If you open Chukki again in that time, the same process comes back.

## Icon

The source is `assets/icon/Chukki.icon`, made with Icon Composer. macOS 26 and later draws its light, dark, clear and tinted looks from `Assets.car`, and older versions use `Chukki.icns`. After a change:

```sh
xcrun actool assets/icon/Chukki.icon --compile /tmp --app-icon Chukki --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist /tmp/p.plist
cp /tmp/Assets.car assets/icon/
```
