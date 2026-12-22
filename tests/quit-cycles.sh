#!/bin/zsh
# quit-cycles.sh <n> <HOOKS Chukki.app>: 7 Chrome windows of its own, then n starts and quits of the windowed test
# copy; windows must come home, streams must stop, the window server must stay
(($# >= 2)) && [[ -d "$2" ]] || {
  print "usage: tests/quit-cycles.sh <n> <HOOKS Chukki.app>"; exit 2
}
A=$2
S=$(mktemp -d)
trap '/bin/rm -rf "$S"' EXIT
B=$A/Contents/MacOS/Chukki
L=${A:h}/run.log
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1e9); exit}'; }
wins() { swift -e 'import CoreGraphics
for w in (CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]]) ?? [] where (w["kCGWindowOwnerName"] as? String) == "Google Chrome" && (w["kCGWindowLayer"] as? Int) == 0 {
  guard let b = w["kCGWindowBounds"] as? [String: CGFloat], let x = b["X"], let y = b["Y"], let wd = b["Width"], let ht = b["Height"], let num = w["kCGWindowNumber"] as? Int else { continue }
  if wd > 300, ht > 200, (w["kCGWindowAlpha"] as? Double ?? 1) > 0 { print(num, Int(x), Int(y), Int(wd), Int(ht)) } }' | sort -n; }
pgrep -x Chukki >/dev/null && {
  print "a Chukki runs"; exit 2
}
W=$(pgrep -x WindowServer)
a=$(wins | cut -d' ' -f1 | sort)
for i in {1..7}; do
  open -na "Google Chrome" --args --incognito
  sleep 1.5
done
sleep 2
mine=($(comm -13 <(print -l ${(f)a}) <(wins | cut -d' ' -f1 | sort)))
print "opened ${#mine}: $mine"
i=0
for id in $mine; do
  open -n -W $A --args --hooks --frame $id $((100 + i * 30)) $((80 + i * 25)) 1000 700
  ((i++))
done
sleep 1
wins >$S/w0
r=0
for k in {1..$1}; do
  open -n $A --args --hooks ${=ARGS:---windowed}
  sleep 8
  pkill -TERM -x Chukki
  for i in {1..400}; do
    pgrep -x Chukki >/dev/null || break
    sleep 0.05
  done
  sleep 3
  wins >$S/w1
  d=$(diff $S/w0 $S/w1 | /usr/bin/grep -c '^[<>]')
  print "$k: $(/usr/bin/grep -hE 'quit: ([0-9]+ streams|gone|[0-9]+ Chrome)' $L | sed -E 's/^[0-9.]+s quit: //' | tr '\n' ';') windows not home: $d"
  ((d)) && {
    diff $S/w0 $S/w1
    r=1
  }
  [[ $(pgrep -x WindowServer) == $W ]] || {
    print "STOP: new window server"; exit 1
  }
  /usr/bin/grep -qE 'quit: [1-9][0-9]* streams stopped' $L || {
    print "STOP: no streams stopped row"
    r=1; break
  }
done
open -n -W $A --args --hooks --sweep $mine # as an app: from a shell it has no Accessibility permission
((r)) && print "FAIL quit cycles" || print "PASS quit cycles: window server $W the same"; exit $r
