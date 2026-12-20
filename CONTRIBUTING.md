# Contributing

Bug reports, ideas and pull requests are welcome.

## Reporting a bug

Open an issue and say what you did, what you expected and what happened. Add your macOS and Chrome versions. The log in `~/Library/Logs/Chukki/run.log` often shows the cause, but it contains the titles of your windows, so read it before you attach any of it.

## Making a change

1. Fork the repository and create a branch.
2. Read [how it works](docs/how-it-works.md). [PRODUCT.md](PRODUCT.md) says what Chukki is for, and [DESIGN.md](DESIGN.md) how it looks and behaves.
3. Make the change. If it fixes a bug, add a check that fails without it.
4. Run these:

   ```sh
   xcrun swift-format format -i -r -p Sources tests
   scripts/build.sh
   tests/offscreen.sh
   ```

5. Open a pull request against `main`. CI runs the same checks.

Read [Hidden displays can freeze the Mac](docs/development.md#hidden-displays-can-freeze-the-mac) before you run the screen tests or touch `HiddenDisplay.swift` or `Quit.swift`.

Please leave `VERSION` alone in a feature pull request. [Releases](docs/releasing.md) are made separately.

By contributing you agree that your work is under the [MIT license](LICENSE).
