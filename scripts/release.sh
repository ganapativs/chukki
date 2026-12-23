#!/bin/sh
# Packages Chukki for download into dist/: a disk image, a zip and their checksums, for Apple silicon and Intel. The
# release workflow runs it.
# SIGN names the certificate; without it, a Developer ID in the keychain is used. Only a Developer ID can be
# notarized by Apple, with the login that
# `xcrun notarytool store-credentials chukki` keeps.
set -e
cd "$(dirname "$0")/.."
OUT=$PWD/dist
SIGN=${SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}' || true)}
[ -n "$SIGN" ] || {
  echo "no certificate: set SIGN, or add a Developer ID Application certificate"; exit 1
}
D=$(mktemp -d)
trap 'rm -rf "$D"' EXIT
STAMP=""
case $SIGN in "Developer ID"*) STAMP=--timestamp ;; esac
notarize() { case $SIGN in "Developer ID"*) xcrun notarytool submit "$1" --keychain-profile chukki --wait ;; esac; }
staple() { case $SIGN in "Developer ID"*) xcrun stapler staple "$1" ;; esac; }
cp -R Sources assets scripts VERSION "$D/"
if [ -d extension ]; then
  cp -R extension "$D/"
  find "$D/extension" \( -name '__pycache__' -o -name '*.pyc' -o -name '.DS_Store' \) -prune -exec rm -rf {} +
fi
find "$D/assets" -name '.DS_Store' -delete
(cd "$D" && ARCHS="arm64 x86_64" SIGN="$SIGN" sh scripts/build.sh)
codesign --verify --deep --strict "$D/Chukki.app"
rm -rf "$OUT"
mkdir -p "$OUT" "$D/image"
COPYFILE_DISABLE=1 ditto -c -k --keepParent "$D/Chukki.app" "$OUT/Chukki.zip"
notarize "$OUT/Chukki.zip"
staple "$D/Chukki.app"
COPYFILE_DISABLE=1 ditto -c -k --keepParent "$D/Chukki.app" "$OUT/Chukki.zip"
ditto "$D/Chukki.app" "$D/image/Chukki.app"
find "$D/image" -name '.DS_Store' -delete
ln -s /Applications "$D/image/Applications"
COPYFILE_DISABLE=1 hdiutil create -quiet -volname Chukki -srcfolder "$D/image" -format ULMO -ov "$OUT/Chukki.dmg"
codesign --force ${STAMP:+"$STAMP"} -s "$SIGN" "$OUT/Chukki.dmg"
notarize "$OUT/Chukki.dmg"
staple "$OUT/Chukki.dmg"
(cd "$OUT" && shasum -a 256 Chukki.dmg Chukki.zip >checksums.txt && ls -lh Chukki.dmg Chukki.zip && cat checksums.txt)
