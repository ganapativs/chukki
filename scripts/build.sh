#!/bin/sh
# Builds Chukki.app in the top folder. Needs the Xcode 27 command line tools only.
# ARCHS="arm64 x86_64" builds for both chips; the default is this Mac's own.
set -e
cd "$(dirname "$0")/.."
APP=Chukki.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# made from assets/icon/Chukki.icon (docs/development.md)
cp assets/icon/Assets.car assets/icon/Chukki.icns "$APP/Contents/Resources/"
rm -rf "$APP/Contents/Resources/worlds" && cp -R assets/worlds "$APP/Contents/Resources/worlds"
find "$APP/Contents/Resources/worlds" -name '.DS_Store' -delete
if [ -d extension ]; then
  rm -rf "$APP/Contents/Resources/extension" && cp -R extension "$APP/Contents/Resources/extension"
  find "$APP/Contents/Resources/extension" \( -name '__pycache__' -o -name '*.pyc' -o -name '.DS_Store' \) -prune -exec rm -rf {} +
  [ -f "$APP/Contents/Resources/extension/host/chukki-bridge-host.py" ] && chmod +x "$APP/Contents/Resources/extension/host/chukki-bridge-host.py"
fi
# Optimised. Unoptimised, a walk through the system's window list cost 8 to 81 ms per refresh.
# HOOKS=1: the test copy, with the test hooks (Support.swift), the self-check and its assert()s. Without: the build
# you run, with none of them.
# -target: without it the app opens only on the macOS it was built on.
compile() {
  out=$1; shift
  rm -f "$out"-*
  for a in ${ARCHS:-$(uname -m)}; do xcrun swiftc -target "$a-apple-macosx14.0" -swift-version 5 -warnings-as-errors -import-objc-header Sources/vd.h -lz Sources/*.swift "$@" -o "$out-$a" || return 1; done
  lipo -create "$out"-* -output "$out" && rm -f "$out"-*
}
# QUICK=1 with it: not optimised, 13 s and not 70 s, for tests that judge no frame times.
if [ -n "$HOOKS" ]; then
  OPT=-O
  [ -z "$QUICK" ] || OPT="-Onone -num-threads $(sysctl -n hw.ncpu)"
  compile "$APP/Contents/MacOS/Chukki" $OPT -wmo -assert-config Debug -D HOOKS
else
  CHECK=$(mktemp -d)
  CHECK_PID=""
  cleanup_check() {
    if [ -n "$CHECK_PID" ] && kill -0 "$CHECK_PID" 2>/dev/null; then
      kill "$CHECK_PID" 2>/dev/null || true
      wait "$CHECK_PID" 2>/dev/null || true
    fi
    rm -rf "$CHECK"
  }
  trap cleanup_check EXIT # the same source, unoptimised, only to run the self-check
  ARCHS=$(uname -m) compile "$CHECK/Chukki" -Onone -D HOOKS &
  CHECK_PID=$!
  compile "$APP/Contents/MacOS/Chukki" -O -wmo -Xlinker -dead_strip
  wait "$CHECK_PID"
  CHECK_PID=""
fi
# The build you run must hold no hook code (#if HOOKS in WebTest.swift and E2E.swift; this proves it). A string of
# 15 bytes or less lives in the
# instructions, so only a long one shows ("settings.request: ", 18 bytes; not "settings.request" alone: the
# self-check's assert texts keep that). The test copy must hold each, or the check is blind.
for s in 'settings.request: ' 'E2E VOID' 'the same picture is the same at every phase'; do
  n=$(strings "$APP/Contents/MacOS/Chukki" | grep -cF "$s" || true)
  if [ -n "$HOOKS" ]; then [ "$n" -gt 0 ] || {
    echo "hook check is blind: no '$s' in the test copy"; exit 1
  }; elif [ "$n" -gt 0 ]; then
    echo "hooks found in the build you run: '$s'"; exit 1
  fi
done
# local symbols: about 0.6 MB of a 2.3 MB binary; a crash log still names the exported ones
strip -x "$APP/Contents/MacOS/Chukki"
cat >"$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.chukki.mac</string>
  <key>CFBundleName</key><string>Chukki</string>
  <key>CFBundleExecutable</key><string>Chukki</string>
  <key>CFBundleIconName</key><string>Chukki</string>
  <key>CFBundleIconFile</key><string>Chukki</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>VERSION</string>
  <key>CFBundleDisplayName</key><string>Chukki</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
</dict></plist>
EOF
# Verify bundle completeness before signing so missing worlds, icons, or extension files fail fast.
for req in Assets.car Chukki.icns; do
  [ -f "$APP/Contents/Resources/$req" ] || { echo "missing bundle resource: $req"; exit 1; }
done
for w in assets/worlds/*.heic; do
  [ -f "$w" ] || continue
  base=$(basename "$w")
  [ -f "$APP/Contents/Resources/worlds/$base" ] || { echo "missing bundled world: $base"; exit 1; }
done
if [ -d extension ]; then
  for req in manifest.json background.js host/chukki-bridge-host.py; do
    [ -f "$APP/Contents/Resources/extension/$req" ] || { echo "missing bundled extension file: $req"; exit 1; }
  done
  [ -x "$APP/Contents/Resources/extension/host/chukki-bridge-host.py" ] || {
    echo "bundled bridge host is not executable"; exit 1
  }
fi
V=$(tr -d '[:space:]' < VERSION)
if [ -z "$BUILD_ID" ] && git rev-parse --short HEAD >/dev/null 2>&1; then
  BUILD_ID=$(git rev-parse --short HEAD)
  git diff --quiet --ignore-submodules HEAD 2>/dev/null || BUILD_ID="$BUILD_ID-dirty"
fi
B=${BUILD_ID:-$V}
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $V" -c "Add :CFBundleVersion string $B" "$APP/Contents/Info.plist"
# Sign with the Apple Development certificate when one exists: macOS then keeps the 2 permission grants across
# rebuilds.
# Without one the signature is ad hoc and every rebuild resets the grants.
# SIGN: another certificate, for a release (scripts/release.sh). Apple wants a time stamp with a Developer ID.
ID=${SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}' || true)}
# Hardened runtime : no code injected at launch (DYLD_INSERT_LIBRARIES) runs inside this app's Screen Recording and
# Accessibility grants.
STAMP=""
case $ID in "Developer ID"*) STAMP=--timestamp ;; esac
codesign --force --options runtime ${STAMP:+"$STAMP"} -s "${ID:--}" "$APP"
codesign --verify --deep --strict "$APP"
[ -n "$ID" ] && echo "signed with ${SIGN:-Apple Development certificate}" || echo "signed ad hoc: grants reset on each rebuild"
"${CHECK:-$APP/Contents/MacOS}/Chukki" --selfcheck
