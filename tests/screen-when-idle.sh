#!/bin/zsh
# screen-when-idle.sh: decides if a build may be installed. Runs the P0 groups of screen.sh on $TEST_APP (a signed
# test copy),
# runs after you have been idle for 120 s (IDLE_SECONDS; waits up to 3 h), so the test's mouse and keys never fight
# yours.
# Exit 0: every P0 row passed; exit 1: a FAIL (the build must not be installed). Results: $TEST_OUT/all.txt. Usage:
# screen-when-idle.sh [group ...]
W=${0:A:h}
OUT=${TEST_OUT:-${TMPDIR:-/tmp}/chukki-screen-tests}
export TEST_OUT=$OUT
mkdir -p $OUT
(($#)) || set -- p0feel p0heal p0picks p0leak p0mini p0full p0click p0focus p0scroll p0keys p0menus p0resize p0bars p0stage p0many p0space p0e2e p0windowed qY05 qW1 qW2 qW3
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1e9); exit}'; }
defaults export app.chukki.mac $OUT/prefs-before.plist
: >$OUT/all.txt
# Each launch of the test copy registers it with Launch Services: take it out again on every exit, or a stopped run
# leaves its copy in the app list.
oneapp() { /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u ${TEST_APP:-$W/../Chukki.app} >/dev/null 2>&1; }
quitit() {
  pkill -TERM -x Chukki
  local i
  for i in {1..100}; do
    pgrep -x Chukki >/dev/null || return 0
    sleep 0.25
  done; return 1
} # the quit takes 2.6 s for each hidden display and 2.6 s more; nothing may start or be written before its end
UP=
pgrep -x Chukki >/dev/null && UP=1
SMG=
trap 'bye; oneapp' EXIT
bye() {
  [[ $SMG == 1 ]] && defaults write com.apple.WindowManager GloballyEnabled -bool true
  [[ -n $UP ]] && ! pgrep -x Chukki >/dev/null && open ${TEST_MAINAPP:-/Applications/Chukki.app}
  # On any exit, void runs included, the app you had open is opened again. Idle is checked once, before the first
  # group, because the tests' own events reset the idle clock. The run also waits while an app records sound or a call
  # window shows (RUN_NOW=1 skips this), and a locked screen shows no window, so that run would be void.
}
locked() { ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; }
swiftc -O -suppress-warnings -o $OUT/busy $W/screen/call-check.swift || exit 2
for i in {1..4320}; do
  ! locked && [[ $(idle) -ge ${IDLE_SECONDS:-120} ]] && { [[ -n $RUN_NOW ]] || $OUT/busy; } && break
  sleep 10
done
locked && {
  print "== void: the screen is locked" | tee -a $OUT/all.txt; exit 2
}
caffeinate -d -w $$ & # the screen stays on while the tests run, not while they wait
# A system dialog over the screen (UserNotificationCenter, the screen recording prompt) leaves every stream at 0
# pictures with no error and voids the run.
# Exit 2: no verdict.
sysdlg() { swift -e 'import CoreGraphics; print(((CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []).filter { ($0[kCGWindowOwnerName as String] as? String) == "UserNotificationCenter" }.count)' 2>/dev/null; }
# The test copy clicks Allow (do=consent),
# only when the prompt's text names Chukki and the screen; macOS ignores an Accessibility press there. The prompt
# comes for each new path a copy runs from.
consent() {
  local a=${TEST_APP:-$W/../Chukki.app}
  local d=${a:h}
  pgrep -x Chukki >/dev/null && quitit
  /bin/rm -f "${d:?}/settings.request"
  open -n $a --args --hooks
  sleep 4
  print -r -- "do=consent" >$d/settings.request
  sleep 3
  quitit
  print "== a system dialog was on screen: do=consent sent, $(sysdlg) left" >>$OUT/all.txt
}
[[ $(sysdlg) == 0 ]] || consent
[[ $(sysdlg) == 0 ]] || {
  print "== void: a system dialog (UserNotificationCenter) is on screen and is not this app's screen prompt, or the click did not answer it" | tee -a $OUT/all.txt; exit 2
}
# Each group's launch turned Stage Manager off and its quit turned it back on.
# desktop moved twice per group. With more than one group: off once here, back on once at any exit. A single group
# still tests the app's own off and on (q_sigterm).
SMG=$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null)
if (($# > 1)) && [[ $SMG == 1 ]]; then defaults write com.apple.WindowManager GloballyEnabled -bool false; else SMG=; fi
WS=$(pgrep -x WindowServer)
for g in "$@"; do
  # If the window server stops at a quit, macOS opens a new session. Nothing more is started or put back then, so
  # the script does not carry on in it.
  [[ -n $WS && $(pgrep -x WindowServer) == $WS ]] || {
    print "== void: the window server is not the one this run began with; stopped before $g" | tee -a $OUT/all.txt
    trap - EXIT; exit 2
  }
  # Stop on a closed lid, a lock, or a stage left alone in the last group: the run would go on under your hands,
  # and a second lid close froze the Mac.
  { locked || ioreg -r -k AppleClamshellState -d1 | grep -q '"AppleClamshellState" = Yes' || grep -qs 'became the main display' $OUT/all.txt $OUT/*.log(N); } && {
    print "== void: the lid was closed or the screen locked before $g" | tee -a $OUT/all.txt; exit 2
  }
  # A prompt can come up in the middle of a run and fail rows under it. replayd also leaks pipes (217 open files
  # after a run, limit 256): at the limit new streams get no queue (err=24) and the run is void. Record it per
  # group and stop before the limit.
  [[ $(sysdlg) == 0 ]] || consent
  rfd=$(lsof -p $(pgrep -x replayd) 2>/dev/null | wc -l | tr -d ' ')
  ((rfd > 180)) && {
    print "== void: replayd holds $rfd open files (limit 256); the owner restarts it (killall replayd), then run $g onward again" | tee -a $OUT/all.txt
    quitit
    defaults import app.chukki.mac $OUT/prefs-before.plist; exit 2
  }
  print "== $g $(date +%T) replayd_files=$rfd" >>$OUT/all.txt
  # G2: the cost the app puts on the rest of the Mac. Every 5 s: cpu (% of one core) and memory of WindowServer,
  # replayd (capture) and Chrome (all its processes, your tabs too).
  { while :; do
    ps -A -o %cpu=,rss=,comm= | awk -v t=$(date +%s) '/WindowServer$/ {w+=$1; wm+=$2} /replayd$/ {r+=$1; rm+=$2} /Google Chrome/ {c+=$1; cm+=$2} END {print t, w, wm, r, rm, c, cm}'
    sleep 5
  done; } >$OUT/$g.sys &
  sp=$!
  /bin/rm -f $OUT/$g.log # the void check below must not read the log of an older gate run
  zsh $W/screen.sh $g >$OUT/$g.out 2>&1
  kill $sp 2>/dev/null
  cat $OUT/results.txt >>$OUT/all.txt
  # A quit during a stream start can leave the stream on in replayd for good. It costs WindowServer and spoils
  # every later number. The app is closed here, so nobody's pictures may fail.
  sleep 2
  dead=$(/usr/bin/log show --last 2s --style compact --predicate 'process == "replayd" AND eventMessage CONTAINS "_SCRemoteQueue_Enqueue"' 2>/dev/null | grep -oE 'remoteQueue=0x[0-9a-f]+' | sort -u | wc -l | tr -d ' ')
  ((dead == 0)) || { print "FAIL $g left $dead capture streams on in replayd" | tee -a $OUT/all.txt >>$OUT/results.txt; }
  # A group that aborted writes no FAIL row. No verdict row means it did not run, which counts as a fail, not a pass.
  grep -qE '^(PASS|FAIL)' $OUT/results.txt || print "FAIL $g: no PASS and no FAIL row, the group did not run: $(tail -1 $OUT/results.txt)" | tee -a $OUT/all.txt
  awk -v g=$g '{n++; w+=$2; r+=$4; c+=$6; if ($3>wm) wm=$3; if ($5>rm) rm=$5; if ($7>cm) cm=$7} END {if (n) printf "SYS %s: %d samples; WindowServer cpu avg %.1f%% mem max %d MB; replayd cpu avg %.1f%% mem max %d MB; Chrome cpu avg %.1f%% rss sum max %d MB (shared pages counted per process)\n", g, n, w/n, wm/1024, r/n, rm/1024, c/n, cm/1024}' $OUT/$g.sys >>$OUT/all.txt
  /bin/cp -f ${TEST_APP:h}/run.log $OUT/$g.log 2>/dev/null
  # A group with no captured picture at all tested nothing (G1): stop, with no verdict.
  # New streams that send nothing ("left to the Stale watch", the G1 row) while replayd logs invalid-queue errors
  # also void the run.
  { grep -qE 'captured=[1-9]' $OUT/$g.log && (($(grep -c 'left to the Stale watch' $OUT/$g.log) < 3)); } || {
    print "== void: group $g had no captured picture, or 3 or more streams that never sent one; capture is down, see the replayd check" | tee -a $OUT/all.txt
    quitit
    defaults import app.chukki.mac $OUT/prefs-before.plist; exit 2
  }
done
quitit
defaults import app.chukki.mac $OUT/prefs-before.plist
print "== done $(date +%T): $(grep -c '^PASS' $OUT/all.txt) pass, $(grep -c '^FAIL' $OUT/all.txt) fail, $(grep -c '^LOOK' $OUT/all.txt) to look at" | tee -a $OUT/all.txt
! grep -q '^FAIL' $OUT/all.txt
