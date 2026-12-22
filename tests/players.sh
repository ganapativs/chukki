#!/bin/zsh
# players.sh [mackey|quick|last|moves|real [<site>,...]]: the playing bar with real players, in sight and covered, off
# the screen (about 3 minutes). It opens its own quiet Chrome profile and removes it again; Chukki must be closed or
# it takes the test windows in. mackey adds the media key; quick takes 1 minute; last: only the tab behind and the page of posts.
pgrep -x Chukki >/dev/null && {
  print "Chukki is open: quit it first"; exit 2
}
W=${0:A:h}/..
D=$(mktemp -d)
D=${D:A}
LS=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
defaults export app.chukki.mac "$D/prefs-before.plist" 2>/dev/null
finish() {
  curl -s -m 20 http://127.0.0.1:8941/end >/dev/null
  [[ -n $N ]] && wait "$N" 2>/dev/null
  "$LS" -u "$D/Chukki.app" 2>/dev/null
  defaults export app.chukki.mac "$D/prefs-after.plist" 2>/dev/null
  if [[ -f "$D/prefs-before.plist" ]]; then
    cmp -s "$D/prefs-before.plist" "$D/prefs-after.plist" || {
      print "the app's settings changed, put back"
      defaults import app.chukki.mac "$D/prefs-before.plist"
    }
  fi
  /bin/rm -rf "$D"
}
trap finish EXIT
/bin/cp -R "$W/Sources" "$W/assets" "$W/scripts" "$W/VERSION" "$D/"
if [[ -d "$W/extension" ]]; then
  /bin/cp -R "$W/extension" "$D/"
fi
/bin/cp "$W/tests/players/PlayerTests.swift" "$D/Sources/"
cd "$D"
python3 "$W/tests/players/prepare.py" || exit 2
HOOKS=1 QUICK=1 sh scripts/build.sh >build.log 2>&1 &
C=$!
node "$W/tests/players/browser.mjs" "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" "$D/profile" "$W/tests/players" $([[ $1 == real ]] && print "${2:-real}") &
N=$!
wait "$C" || {
  grep -E 'error:|Assert|Fatal' build.log | head; exit 2
}
SECONDS=0
most=40  # seconds; the test's own pages are there in 5
[[ $1 == real ]] && most=120
until [[ -n $(curl -s -m 2 http://127.0.0.1:8941/ready) ]]; do
  kill -0 "$N" 2>/dev/null && ((SECONDS < most)) || {
    print "the test browser did not start in $SECONDS s"; exit 2
  }
  sleep 0.1
done
open -n -g -W "$D/Chukki.app" --args --hooks --players "$1"
grep -E "PASS|FAIL|play:|media:|song:|moves:" run.log | cut -c1-420
[[ -n $KEEP ]] && /bin/cp -f run.log "$KEEP"
least=18
[[ $1 == quick ]] && least=10
[[ $1 == real ]] && least=6
print "players: $(grep -c ' PASS ' run.log) pass, $(grep -c ' FAIL ' run.log) fail"
[[ $(grep -c ' PASS ' run.log) -ge $least && $(grep -c ' FAIL ' run.log) == 0 ]]
