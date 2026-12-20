# Releasing

Merging a new version number to `main` publishes a release. Nothing else is done by hand.

1. On a branch, run `scripts/bump.sh patch`, `minor` or `major`. It raises `VERSION` and adds the commits since the last release to `CHANGELOG.md`.
2. Edit that list so it tells a user what changed.
3. Merge to `main`.

The [release workflow](../.github/workflows/release.yml) tests every push to `main`. If `VERSION` has no release yet, it builds for Apple silicon and Intel, signs the app, and publishes `Chukki.dmg`, `Chukki.zip` and `checksums.txt` with the notes from `CHANGELOG.md`. A failed run can be started again from the Actions tab.

`install.sh` always takes the latest release, so it never needs a change.

## Signing

Releases are signed with a self-signed certificate named Chukki. macOS ties the Screen Recording and Accessibility permissions to it, so updates keep them. If the certificate changes, everyone has to allow both again.

It lives in two repository secrets: `SIGNING_CERTIFICATE`, a base64 PKCS #12 file, and `SIGNING_PASSWORD`.

## Notarization

Apple only notarizes apps signed with a Developer ID, which needs a paid developer account. Without it, macOS stops the first launch of an app downloaded with a browser. With a Developer ID Application certificate in your keychain, `scripts/release.sh` notarizes and staples the app, after you save the login once:

```sh
xcrun notarytool store-credentials chukki
```

To do the same in the workflow, put that certificate into the two secrets, change `SIGN=Chukki` to its name, and add a step that stores the login.
