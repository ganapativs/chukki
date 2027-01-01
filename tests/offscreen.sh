#!/bin/zsh
# offscreen.sh [folder for pictures]: every stack rule and the playing bar's card and looks (CardTests.swift), with
# real mouse events but off the screen. Safe while you use the Mac: no Chrome, no permission, no hidden display.
# It has settings of its own (app.chukki.offscreen), never the app's. It builds a changed copy of Sources/ in a
# temporary folder (windows that are none, the test file in) and deletes it. Exit 1: a FAIL.
# STAGE60=1: as on a 60 Hz screen, which GitHub's machines have.
# ONLY=Conceal,Card: these groups alone (prepare.py has the names). Two runs with different groups can go side by side.
W=${0:A:h}/..
D=$(mktemp -d)
export MINE=app.chukki.offscreen${ONLY:+.${ONLY//,/-}}
OUT=${1:-$D/out}
/bin/mkdir -p "$OUT"
trap '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "${D:A}/Chukki.app" 2>/dev/null; defaults delete $MINE 2>/dev/null; /bin/rm -rf "$D" "$HOME/Library/Application Support/$MINE" "$HOME/Library/Preferences/$MINE.plist"' EXIT
/bin/cp -R "$W/Sources" "$W/assets" "$W/scripts" "$W/VERSION" "$D/"
if [[ -d "$W/extension" ]]; then
  /bin/cp -R "$W/extension" "$D/"
fi
/bin/cp "$W/tests/offscreen/StackTests.swift" "$W/tests/offscreen/CardTests.swift" "$W/tests/offscreen/FirstRunTests.swift" "$W/tests/offscreen/ShortcutTests.swift" "$W/tests/offscreen/NextGenTests.swift" "$W/tests/offscreen/ConcealTests.swift" "$W/tests/offscreen/PerfTests.swift" "$W/tests/offscreen/GlassTests.swift" "$D/Sources/"
cd "$D"
python3 "$W/tests/offscreen/prepare.py" || exit 2
HOOKS=1 QUICK=${QUICK:-} sh scripts/build.sh >build.log 2>&1 || {
  grep -E 'error:|Assert|Fatal' build.log | head; exit 2
}
STACK_OUT="$OUT" ./Chukki.app/Contents/MacOS/Chukki --selfcheck ${STAGE60:+--stage60} >out.txt 2>&1
E=$?
((E == 0)) || {
  grep 'Fatal error' out.txt || tail -5 out.txt
  print "FAIL the test copy did not reach its end (exit $E; 143: a screen test ends every Chukki): the rows are not all here" >>out.txt
}
/bin/cp -f out.txt "$OUT/rows.txt"
grep FAIL out.txt
print "off screen: $(grep -c PASS out.txt) pass, $(grep -c FAIL out.txt) fail"
[[ $(grep -c PASS out.txt) -gt ${${ONLY:+10}:-100} && $(grep -c FAIL out.txt) == 0 ]]
