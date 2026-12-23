#!/bin/zsh
# Builds Chukki and puts it into /Applications in place, so macOS keeps its two permissions. Chukki must be closed:
# this script never quits it (a quit ends hidden displays, see docs/development.md).
A=/Applications/Chukki.app
W=${0:A:h:h}
D=$(mktemp -d)
trap '/bin/rm -rf "$D"' EXIT
running() { pgrep -x Chukki >/dev/null; }
# quit a moment ago: it has no Dock icon and ends by itself
off() { lsappinfo info -only ApplicationType "$(lsappinfo find LSDisplayName=Chukki)" 2>/dev/null | grep -q UIElement; }
/bin/cp -R "$W/Sources" "$W/assets" "$W/scripts" "$W/VERSION" "$D/" || {
  print "not installed: failed to copy source files"; exit 1
}
if [[ -d "$W/extension" ]]; then
  /bin/cp -R "$W/extension" "$D/" && find "$D/extension" \( -name '__pycache__' -o -name '*.pyc' -o -name '.DS_Store' \) -prune -exec rm -rf {} + || {
    print "not installed: failed to copy extension files"; exit 1
  }
fi
(cd "$D" && sh scripts/build.sh) || {
  print "not installed: the build or its self-check failed"; exit 1
}
for i in {1..40}; do running && off && sleep 0.5 || break; done
running && {
  print "not installed: Chukki is open. Quit it, then run this again."; exit 1
}
/bin/mkdir -p ~/Library/Logs/Chukki
defaults export app.chukki.mac ~/Library/Logs/Chukki/prefs-before-install.plist 2>/dev/null
# Replace Contents inside the existing .app so macOS keeps the bundle inode and stale removed resources never fail signing.
/bin/mkdir -p "$A"
# The copy is whole before the old one goes: a full disk leaves the app you have.
/bin/rm -rf "$A/Contents.new" && /usr/bin/ditto "$D/Chukki.app/Contents" "$A/Contents.new" && /bin/rm -rf "$A/Contents" && /bin/mv "$A/Contents.new" "$A/Contents" && codesign --verify --deep --strict "$A" && print "installed $(git -C "$W" rev-parse --short HEAD) in $A" || {
  /bin/rm -rf "$A/Contents.new"; print "not installed: the copy or its signature check failed"; exit 1
}
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "${D:A}/Chukki.app" >/dev/null 2>&1
true
