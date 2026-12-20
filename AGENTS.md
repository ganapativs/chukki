# For agents

Start with [docs/how-it-works.md](docs/how-it-works.md) for the source map and the rules that must stay, and [docs/development.md](docs/development.md) for every build, test, install and log command. [DESIGN.md](DESIGN.md) says how each thing looks and behaves.

1. Never freeze the Mac. Read [Hidden displays can freeze the Mac](docs/development.md#hidden-displays-can-freeze-the-mac) before you start, quit or test the app on a screen, and ask the person at the Mac first.
2. Never quit, restart or replace a running Chukki without their yes.
3. After a change, run `scripts/build.sh` and the formatter. Run `tests/offscreen.sh` if you touched tiles, stacks, the camera, a shortcut, a setting, a card, the playing bar or the equalizer. None of them needs the screen. Run `tests/players.sh` if you touched `Song.swift`, `PlayBar.swift` or `lookMedia`; it needs Chukki closed.
4. Test what you changed, once, on the final code.
5. Add a check for what you fix. Don't weaken an existing test row.
6. Never touch the person's own windows. Tests open and close their own.
7. To release, run `scripts/bump.sh patch|minor|major` on the branch, tidy `CHANGELOG.md`, and merge to `main`. The workflow does the rest ([docs/releasing.md](docs/releasing.md)). Don't create tags or releases by hand.
8. The repository is public. Keep names, addresses, window titles, dates and chat out of code, comments, commits and screenshots. Take screenshots with public pages only.
9. Comments say why the code is the way it is, in plain English. History belongs in git.
