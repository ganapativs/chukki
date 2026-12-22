#!/bin/sh
# Packages Chukki for download into dist/: a disk image, a zip and their checksums, for Apple silicon and Intel. The
# release workflow runs it.
# SIGN names the certificate; without it, a Developer ID in the keychain is used. Only a Developer ID can be
# notarized by Apple, with the login that
# `xcrun notarytool store-credentials chukki` keeps.
set -e
cd "$(dirname "$0")/.."
OUT=$PWD/dist
SIGN=${SIGN:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')}
[ -n "$SIGN" ] || {
  echo "no certificate: set SIGN, or add a Developer ID Application certificate"; exit 1
}
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
notarize() { case $SIGN in "Developer ID"*) xcrun notarytool submit "$1" --keychain-profile chukki --wait ;; esac; }
staple() { case $SIGN in "Developer ID"*) xcrun stapler staple "$1" ;; esac; }
cp -R Sources assets scripts VERSION "$D/"
if [ -d extension ]; then cp -R extension "$D/"; fi
(cd "$D" && ARCHS="arm64 x86_64" SIGN="$SIGN" sh scripts/build.sh)
rm -rf "$OUT"
mkdir -p "$OUT" "$D/image"
ditto -c -k --keepParent "$D/Chukki.app" "$OUT/Chukki.zip"
notarize "$OUT/Chukki.zip"
staple "$D/Chukki.app"
ditto -c -k --keepParent "$D/Chukki.app" "$OUT/Chukki.zip"
ditto "$D/Chukki.app" "$D/image/Chukki.app"
ln -s /Applications "$D/image/Applications"
hdiutil create -quiet -volname Chukki -srcfolder "$D/image" -format ULMO -ov "$OUT/Chukki.dmg"
codesign --force -s "$SIGN" "$OUT/Chukki.dmg"
notarize "$OUT/Chukki.dmg"
staple "$OUT/Chukki.dmg"
(cd "$OUT" && shasum -a 256 Chukki.dmg Chukki.zip >checksums.txt && cat checksums.txt)
