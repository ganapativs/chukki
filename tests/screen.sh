#!/bin/zsh
# screen.sh: the screen tests that the --hooks request lines can drive.
# Usage: screen.sh [group ...]   (no group: all, P0 groups first). screen.sh --list prints the groups and their test
# ids.
# Each test writes "PASS id", "FAIL id reason" or "LOOK id file" to $RES. A LOOK line is a picture or a film to
# judge by eye.
# Safety: abort if a Chrome window is in full screen; settings exported first and put back at each start and at the
# end;
# only windows that do=open made (incognito, public or data: pages); do=mouse refuses any point outside this app's
# windows, outside the
# test window's place on the stage, or over a tile that do=open did not make; do=press refuses unless this app or
# the test window has the keys.
# The app you had open is opened again at the end. Never run this while you use the Mac.
setopt no_nomatch
W=${0:A:h:h} # the checkout this script is in
APP=${TEST_APP:-$W/Chukki.app}
D=${APP:h}
LOG=$D/run.log
MAINAPP=${TEST_MAINAPP:-/Applications/Chukki.app} # your app: opened at the end only if it ran at preflight (UP0)
O=${TEST_OUT:-${TMPDIR:-/tmp}/chukki-screen-tests}
RES=$O/results.txt
DOM=app.chukki.mac
MARS=https://en.wikipedia.org/wiki/Mars
THREE=https://threejs.org/examples/webgl_animation_keyframes.html
TRELLO=https://trello.com/b/nC8QJJoZ/trello-development-roadmap
YT='https://www.youtube.com/watch?v=aqz-KE-bpKQ'
# a page that goes full screen at the key f, as a video does, with no network
PGF='data:text/html,<title>full</title><body%20style="margin:0;height:20000px;background:linear-gradient(%23246,%23c84,%23264)"%20onkeydown="if(event.key==`f`)document.documentElement.requestFullscreen()">'
PG='data:text/html,<title>scroll</title><body%20style="margin:0;height:20000px;background:linear-gradient(%23246,%23c84,%23264,%23a26)">'
# the gradient page is still, and a still page sends no pictures (Tile.swift dirtyRects), so rows that need the page
# to paint at 120 use PGA (a spinning square).
PGA='data:text/html,<title>spin</title><style>@keyframes%20s{to{transform:rotate(1turn)}}</style><body%20style="margin:0;height:20000px;background:linear-gradient(%23246,%23c84,%23264,%23a26)"><div%20style="margin:200px;width:200px;height:200px;background:%23fff;animation:s%201s%20linear%20infinite">'
# B03: open -n makes Chrome take the front before its window comes
POPL='data:text/html,<title>popl</title><body%20style="margin:0;height:100vh"%20onclick="setTimeout(()=>open(`about:blank`,``,`width=400,height=300`),4500)">o'
POP='data:text/html,<title>pop</title><body%20style="margin:0;height:100vh"%20onclick="open(`about:blank`,``,`width=400,height=300`)">o'
SEL='data:text/html,<title>sel</title><select%20style="position:fixed;left:0;top:0;width:100vw;height:100vh;font-size:60px"><option>a<option>b</select>'
ALERT='data:text/html,<title>alert</title><script>setTimeout(()=>alert(1),1500)</script>x'
FILEP='data:text/html,<title>file</title><input%20type=file%20style="position:fixed;left:0;top:0;width:100vw;height:100vh">'
DBL='data:text/html,<title>start</title><p%20ondblclick="document.title=`dbl`"%20style="font-size:120px;margin:0;height:100vh">hello%20world%20hello%20world%20hello%20world</p>'
ASK='data:text/html,<title>ask</title><script>onbeforeunload=e=>{e.preventDefault();e.returnValue=``}</script>x'
LINK='data:text/html,<title>link</title><p%20style="font-size:80px;margin:0;height:40vh">text%20text%20text</p><a%20href="%23x"%20style="font-size:80px">a%20link</a>'
PIP='data:text/html,<title>pip</title><canvas%20id=c%20width=320%20height=180></canvas><video%20id=v%20muted></video><script>let%20x=c.getContext(`2d`),n=0;setInterval(()=>{x.fillStyle=`hsl(${n++%25360},80%25,50%25)`;x.fillRect(0,0,320,180)},16);v.srcObject=c.captureStream();v.play();onclick=()=>v.requestPictureInPicture().then(()=>document.title=`pipok`,e=>document.title=`piperr${e.name}`)</script><body%20style="margin:0;height:100vh">'
JUMPPAGE='data:text/html,<title>testjump</title>x'
# p0feel: the title is the page's scroll position
SY='data:text/html,<title>sy=0</title><body%20style="margin:0;height:20000px;background:linear-gradient(%23246,%23c84,%23264)"%20onscroll="document.title=`sy=`+Math.round(scrollY)">'
TWO='data:text/html,<title>test%20two</title>x'
mkdir -p $O/shots
: >$RES
[[ -f $D/e2e-page.html ]] || /bin/cp -f $W/tests/screen/page.html $D/e2e-page.html
# a file:// address does not load in the incognito test window (the title stays "New Incognito tab")
EP="data:text/html;base64,$(base64 <$D/e2e-page.html | tr -d '\n')"

# ---- output ----
say() { print -r -- "$*" | tee -a $RES; }
pass() { say "PASS $1"; }
fail() { say "FAIL $1 ${(j: :)@[2,-1]}"; }
look() { say "LOOK $1 ${(j: :)@[2,-1]}"; }
# One test: tst id starts it (log mark M, no reason yet); chk <reason> <command...> keeps the first failed reason;
# ok prints PASS or FAIL.
tst() {
  CUR=$1
  WHY=
  M=$(lines)
}
chk() {
  local r=$1; shift
  "$@" || { [[ -z $WHY ]] && WHY=$r; }; return 0
}
ok() { if [[ -z $WHY ]]; then pass $CUR; else fail $CUR "$WHY"; fi; }

# ---- the log ----
lines() { [[ -f $LOG ]] && wc -l <$LOG | tr -d ' ' || print 0; }
mk() { M=$(lines); } # a new mark inside a test: later checks see only rows after it
since() { tail -n +$((M + 1)) $LOG 2>/dev/null; }
has() { since | grep -qE -- "$1"; }
hasnt() { ! has "$1"; }
cnt() { since | grep -cE -- "$1"; }
waitfor() {
  local i
  for i in {1..$((${2:-5} * 10))}; do
    has "$1" && return 0
    sleep 0.1
  done; return 1
}
tms() { since | grep -E -m1 -- "$1" | awk '{printf "%.3f", $1+0}'; } # rows start "12.345s " with --hooks (H1)
within() {
  local a=$(tms "$1") b=$(tms "$2")
  [[ -n $a && -n $b ]] && awk -v a=$a -v b=$b -v m=$3 'BEGIN{exit !(b>=a-0.005 && (b-a)*1000<=m)}'
}
# a number from the last row matching $1 (head: its first number)
numin() { since | grep -oE -- "$1" | tail -1 | grep -oE '[0-9]+' | ${2:-tail} -1; }
le() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a!="" && a+0<=b+0)}'; }
ge() { awk -v a="$1" -v b="$2" 'BEGIN{exit !(a!="" && a+0>=b+0)}'; }
near() { awk -v a="$1" -v b="$2" -v d="$3" 'BEGIN{exit !(a!="" && b!="" && (a-b<=d) && (b-a<=d))}'; }
same() { [[ -n $1 && $1 == $2 ]]; }
diff_() { [[ -n $1 && -n $2 && $1 != $2 ]]; } # both known: an empty first probe is no difference (E24)
# meter rows with n new frames or more and a longest stretch of s or less: their count
meterok() {
  has "do: scroll (refused|stopped)" && {
    print 0; return
  }
  since | grep -oE "${3:-canvas}: \[screen frames: [0-9]+ new.*picture [0-9]+\]" | awk -v n=$1 -v s=$2 '{for(i=1;i<=NF;i++) if($i=="new,") k=$(i-1); l=$NF; gsub(/\]/,"",l); if(k>=n && l<=s) c++} END{print c+0}'
}
meteravg() { since | grep -oE "$1: \[screen frames: [0-9]+ new" | grep -oE '[0-9]+' | sort -n | tail -3 | awk '{s+=$1} END{print (NR? s/NR : 0)}'; }
# the last 2 load rows
stillok() { since | grep -oE 'captured=[0-9]+Mpx' | tail -2 | awk -F'[=M]' '$2>20{b=1} END{exit !(NR==2 && !b)}'; }
r14ok() {
  local t=$(tms "size: window $TW is")
  [[ -n $t ]] && since | awk -v t=$t '/canvas: \[screen frames/ {for(i=1;i<=NF;i++) if($i=="new,") k=$(i-1); if($1+0>t && $1+0<=t+1.5 && k>=110) f=1} END{exit !f}'
}
y06ok() { hasnt "space: changed" || has "coming back"; }
# Judge every full second (100 frames or more): the last pan row is the partial second at the gesture's end (7.6% on
# 92 frames) while full seconds passed (3.3%). A frame you see stop is a tick with no move; K once counted frames on
# an event merged into its neighbour (R23: 8 of 118, worst gap 8.6 ms).
# ticks/s of the load row after the pan row, minus M frames moved.
panok() { since | awk '/pan: [0-9]+ events moved/ {for(i=1;i<=NF;i++) if($i=="frames;") m=$(i-1); next} m>0 && match($0,/ticks\/s=[0-9]+/) {k=substr($0,RSTART+8,RLENGTH-8)-m; if(m>=100){n++; if(k>m*0.05) bad++}; m=0} END{exit !(n>0 && !bad)}'; }
topfps() {
  has "do: scroll (refused|stopped)" && return
  since | grep -oE "top=window $1 at [0-9]+/s" | grep -oE '[0-9]+/s' | tr -d '/s' | sort -n | tail -1
}
slowmax() { since | grep -oE 'slow: .* [0-9.]+ ms' | grep -oE '[0-9.]+ ms' | tr -d ' ms' | sort -n | tail -1; }

# ---- the app ----
req() {
  local i
  for i in {1..30}; do
    [[ -f $D/settings.request ]] || break
    sleep 0.1
  done
  print -r -- "$1" >$D/settings.request
  for i in {1..40}; do
    [[ -f $D/settings.request ]] || break
    sleep 0.1
  done
  sleep ${2:-0.5}
}
lastprobe() { since | grep "probe: " | tail -1; }
probe() {
  local n=$(cnt "probe: ") i
  req "do=probe" 0
  for i in {1..30}; do
    (($(cnt "probe: ") > n)) && return 0
    sleep 0.1
  done; return 1
}
pv() { lastprobe | sed 's/ title=.*//' | tr ' ' '\n' | grep -m1 "^$1=" | cut -d= -f2-; }
ptitle() { lastprobe | sed -n 's/.* title=//p'; }
page() { ptitle | grep -oE "$1=[0-9a-z]+" | cut -d= -f2; } # e2e-page.html: clicks= moves= keys= x=
# where a click at that part of the window lands in the page: Chrome's tabs may stand at the left side (56 points)
pagex() { calc ${w:-0} \* $1 - $(page inset); }
vrect() { pv view | tr ',' ' '; } # the test tile on your screen: x y w h
mouse() { req "do=mouse $*" ${MW:-0.6}; }
press() { req "do=press $*" 0.5; }
zoom() { req "do=zoom $*" 0.6; }
goin() { req "do=in" 1.5; }
s0() {
  req "do=leave" 0.2
  zoom 100
}
edgein() {
  s0
  zoom 90
  clickin
}
edgeout() {
  s0
  zoom 90
  clickin
  mouse move tile 1.008 0.5
  sleep 0.4
} # at 100% the window covers the screen (focus mode), so its edges are tested at 90%
clickin() {
  mouse click tile ${1:-0.5} ${2:-0.6}
  sleep 1.2
} # a real click on the tile: in at any zoom, no flight
# The app takes the front back 3 s after launch (AppDelegate), so a first url set before it and sent after it never
# loaded (F01-F05, G01-G05, K03): try up to 3 times until the title changes. PG and PGA need different titles, or a
# failed load goes unseen; a data page's own title must show, else 1.
url() {
  local i w=
  [[ $1 == data:*'<title>'* ]] && w=${${1#*<title>}%%</title>*}
  w=${w//'%20'/ }
  for i in 1 2 3; do
    req "do=url $1" ${2:-5}
    probe
    if [[ -n $w ]]; then [[ $(ptitle) == $w ]] && return 0; else [[ $(ptitle) != "New Incognito tab" ]] && return 0; fi
  done; return 1
}
shot() {
  local n=$(cnt "do: shot, $1.png") i
  req "do=shot $1" 0
  for i in {1..40}; do
    (($(cnt "do: shot, $1.png") > n)) && break
    sleep 0.1
  done
  look $CUR $O/shots/$1.png
}
film() {
  local id=$1 n=$(cnt "film: [0-9]+ pictures") i; shift
  print -rl -- "$@" >$D/film.request
  for i in {1..90}; do
    (($(cnt "film: [0-9]+ pictures") > n)) && break
    sleep 0.1
  done
  /bin/rm -rf $O/film-$id
  [[ -d $D/film ]] && mv $D/film $O/film-$id
  look $CUR $O/film-$id
}
tw() {
  probe
  TW=$(pv test)
  JT=$(pv num)
  OWN=(${(s:,:)$(pv own)})
}
others() { print -l ${OWN:#$JT}; } # the jump numbers of the other windows that do=open made
openmore() {
  local k n
  for k in {1..$1}; do
    mk
    req 'do=open incognito' 0
    waitfor "new: window [0-9]+ asked" 15
    n=$(since | grep -oE 'new: window [0-9]+ asked' | tail -1 | grep -oE '[0-9]+')
    waitfor "stage: window $n is at place" 10
    sleep 1
  done
  tw
}
# sz <preset|WxH>: Window Size on the test window; done when Chrome gave the size (is), the window is at its place
# and the tile shows the new size (shown at: the app's own 300 ms cap, so 1 s)
sz() {
  local m=$M
  mk
  req "do=size $1" 0
  waitfor "size: window $TW is " 5
  waitfor "stage: window $TW is at place" 3
  waitfor "size: window $TW shown at" 1
  sleep 0.3
  M=$m
}
# wr <request> <row regex> [timeout s] [settle s]: the request, then its own log row; later checks still see every
# row since the test began
wr() {
  local m=$M
  mk
  req "$1" 0
  waitfor "$2" ${3:-4}
  sleep ${4:-0}
  M=$m
}
# toastgone: the toast is gone (the checks that use it ask "gone by 7 s": 16 probes, 0.4 s apart, 8 s at most)
toastgone() {
  local i
  for i in {1..16}; do
    probe
    [[ $(pv toast) == false ]] && return 0
    sleep 0.4
  done
}
# quitwait <row regex>: the quit row, then the app gone (50 polls of 0.1 s), then 1 s for the Spaces to settle
quitwait() {
  waitfor "$1" 8
  local i
  for i in {1..200}; do
    running || break
    sleep 0.1
  done
  sleep 1
}
info() { swift -e 'import CoreGraphics; import Foundation; let a = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? []
let c = a.filter { ($0[kCGWindowOwnerName as String] as? String) == "Google Chrome" && ($0[kCGWindowLayer as String] as? Int) == 0 }
let m = a.filter { ($0[kCGWindowOwnerName as String] as? String) == "Google Chrome" && ($0[kCGWindowLayer as String] as? Int) == 101 }
let full = c.contains { (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Y"] ?? 1) == 0 && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Width"] ?? 0) >= 1728 }
print("chrome_on_screen=\(c.count) chrome_full=\(full) chrome_menus=\(m.count)")' 2>/dev/null | tail -1; }
fsn() { swift -e 'import Foundation
@_silgen_name("CGSMainConnectionID") func cid() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces") func spaces(_ c: Int32) -> CFArray
let d = (spaces(cid()) as? [[String: Any]]) ?? []
print(d.flatMap { ($0["Spaces"] as? [[String: Any]]) ?? [] }.filter { ($0["type"] as? Int) == 4 }.count)' 2>/dev/null | tail -1; }
ptr() { swift -e 'import CoreGraphics; let p = CGEvent(source: nil)!.location; print(CGDisplayBounds(CGMainDisplayID()).contains(p) ? "main" : "off")' 2>/dev/null | tail -1; }
# activate <bundle id>: that app front (no reopen, so no new window); open -b only if the system refused the activation
activate() {
  local f=$(swift -e "import AppKit; _ = NSRunningApplication.runningApplications(withBundleIdentifier: \"$1\").first?.activate(); RunLoop.main.run(until: Date().addingTimeInterval(0.5)); print(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? \"\")" 2>/dev/null | tail -1)
  [[ $f == $1 ]] || open -b $1
}
calc() { awk "BEGIN{print $*}" 2>/dev/null; }
quitapp() {
  pkill -TERM -x Chukki
  local i
  for i in {1..100}; do
    sleep 0.25
    pgrep -x Chukki >/dev/null || return 0
  done; return 1
}
running() { pgrep -x Chukki >/dev/null; }

# start <flags...>: the app fresh with the settings of before; leftover test windows of a quit test closed; one test
# window unless NOTW=1.
start() {
  quitapp || {
    say "ABORT: a Chukki is still running"; exit 3
  }
  defaults import $DOM $O/prefs-before.plist
  local id
  # the import wiped them: do=close <id> needs them
  for id in $LEFT; do defaults write $DOM hookWindows -array-add -integer $id; done
  /bin/rm -f $LOG $D/settings.request $D/film.request
  M=0
  TW=
  open -n $APP --args "$@"
  waitfor "stage: .* places" 20 || return 1
  waitfor "stage: window [0-9]+ is at place" 6
  for id in $LEFT; do
    req "do=close $id" 0
    waitfor "closed: window $id" 4
  done
  LEFT=()
  ((NOTW)) && return 0
  mk
  req 'do=open incognito' 0
  waitfor "new: window [0-9]+ asked" 15 || return 1
  local n=$(since | grep -oE 'new: window [0-9]+ asked' | tail -1 | grep -oE '[0-9]+')
  waitfor "stage: window $n is at place" 8
  sleep 1.5
  M=0
  tw
  [[ -n $TW && $TW != nil ]]
}
# stop: the test windows closed (by the app, only those do=open made), the log and the shots kept, the app quit.
stop() {
  if running; then [[ -n $TW ]] && {
    mk
    req "do=close" 0
    waitfor "do: close" 3
    local n=$(since | grep -oE 'window\(s\) \[[0-9, ]*\]' | tail -1 | grep -oE '[0-9]+' | wc -l | tr -d ' ') i
    for i in {1..$((80 + n * 5))}; do
      (($(cnt "closed: window [0-9]+") >= n)) && break
      sleep 0.1
    done
    sleep 1
  }; fi
  /bin/cp -f $LOG $O/$G.log 2>/dev/null
  [[ -d $D/shots ]] && {
    mv $D/shots/*.png $O/shots/ 2>/dev/null
    /bin/rm -rf $D/shots
  }
  quitapp
  TW=
}
quitted() {
  LEFT+=(${(s:,:)1})
  TW=
} # test windows left open by a quit test: closed at the next start

# ---- once ----
DONE=0
# killmine: only the screenshot processes that F20's Command-Shift-4 started (not in SCPRE, taken just before it).
# The user's own screenshot is never touched.
killmine() {
  ((F20RAN)) || return 0
  local p
  for p in $(pgrep -f screencapture); do [[ $SCPRE == *" $p "* ]] || kill -KILL $p 2>/dev/null; done
}
F20RAN=0 # killmine does nothing in a group where F20 did not press Command-Shift-4
finish() {
  ((DONE)) && return
  DONE=1
  quitapp
  killmine # a crosshair F20 left covers the screen: every do=mouse and do=scroll of the next group is refused
  ((${#LEFT})) && {
    open -n $APP --args --hooks --sweep $LEFT
    sleep 4
    LEFT=()
  } # the sweep closes leftover test windows and file dialogs by number, with no pointer and no key
  defaults import $DOM $O/prefs-before.plist && say "settings put back"
  say "post: $(info); Stage Manager before=$SM0 now=$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null); full-screen Spaces before=$N0 now=$(fsn)"
  ((${#LEFT})) && say "NOTE: test windows still open after a quit test: $LEFT (close them in Chrome)"
  [[ -n $UP0 ]] && open -n $MAINAPP
  say "pass=$(grep -c '^PASS' $RES) fail=$(grep -c '^FAIL' $RES) look=$(grep -c '^LOOK' $RES)"
}
preflight() {
  PRE=$(info)
  say "pre: $PRE"
  case $PRE in *chrome_full=true*)
    say "ABORT: a Chrome window is in full screen"; exit 2
    ;;
  esac
  SM0=$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null)
  UP0=
  running && UP0=1
  quitapp || {
    say "ABORT: a Chukki is still running"; exit 3
  } # before the export: the app saves its view and places as it quits
  defaults export $DOM $O/prefs-before.plist || {
    say "ABORT: settings not exported"; exit 2
  }
  TH0=$(defaults read $DOM theme 2>/dev/null)
  TH0=${TH0:-Graphite}
  N0=$(fsn)
  LEFT=(${=TEST_LEFT}) # TEST_LEFT: numbers of test windows an earlier run left open
  read SW SH <<<"$(swift -e 'import CoreGraphics; let b = CGDisplayBounds(CGMainDisplayID()); print(Int(b.width), Int(b.height))' 2>/dev/null | tail -1)"
  say "full-screen Spaces before=$N0, main display ${SW}x${SH}, Stage Manager=$SM0, theme=$TH0"
}
# view fractions of a CG screen point (the canvas fills the main display in full screen)
fx() { awk -v a=$1 -v b=$SW 'BEGIN{printf "%.4f", a/b}'; }
fy() { awk -v a=$1 -v b=$SH 'BEGIN{printf "%.4f", a/b}'; }

# ======================= P0 =======================
sizechk() { # $1 asked WxH
  chk "no asked $1 row" has "size: window $TW asked $1"
  chk "no is row" has "size: window $TW is [0-9]+x[0-9]+"
  chk "no stream row in 300 ms of is" within "size: window $TW is" "stream: window $TW" 300
  chk "no shown row in 300 ms" has "size: window $TW shown at .* after ([0-9]|[0-9][0-9]|[12][0-9][0-9]|300) ms$"
}

#
f02() {
  local z c0 s o w
  tst F02
  for z in 25 46; do
    s0
    zoom $z
    probe
    c0=$(page clicks)
    s=$(pv scale)
    o=$(pv offset)
    w=${$(pv size)%x*}
    mk
    mouse click tile 0.3 0.5
    sleep 1
    probe
    chk "no click=true at $z%" has "in: window $TW .* click=true"
    chk "a flight at $z%" hasnt "flight:"
    chk "the zoom went from $s to $(pv scale)" same "$(pv scale)" "$s"
    chk "the view moved" same "$(pv offset)" "$o"
    chk "no page click at $z%" diff_ "$(page clicks)" "$c0"
    chk "page click x $(page x) not 0.3 of $w at $z%" near "$(page x)" $(pagex 0.3) 6
  done
  ok
}
# a click must never do nothing: ten clicks from the canvas into the page, all ten must arrive
f38() {
  local i c0
  tst F38
  s0
  probe
  c0=$(page clicks)
  for i in {1..10}; do
    ((i > 1)) && req "do=leave" 0.4
    mouse click tile 0.4 0.5
    sleep 0.5
  done
  sleep 0.5
  probe
  chk "$(($(page clicks) - c0)) of 10 clicks reached the page" same "$(page clicks)" $((c0 + 10))
  ok
}
# a click on a tile while the view still zooms out after a four-finger tap, and again at rest; a click on the title
# is the way in
f33() {
  local s c0
  tst F33
  s0
  goin
  probe
  c0=$(page clicks)
  mk
  req "do=fingers tap4" 0.1
  mouse click tile 0.5 0.85
  sleep 1
  probe
  chk "the click in the zoom out never reached the page" diff_ "$(page clicks)" "$c0"
  s=$(pv scale)
  # low in the window it slides down under the pointer, so a click aimed at its middle lands on its title, which
  # does zoom
  chk "a click in the zoom out went to $s" le "$s" 0.61
  c0=$(page clicks)
  mouse click tile 0.4 0.5
  sleep 1
  probe
  chk "the second click changed the zoom from $s to $(pv scale)" same "$(pv scale)" "$s"
  chk "the page did not get the second click" diff_ "$(page clicks)" "$c0"
  req "do=leave" 0.2
  mouse click view title
  sleep 1
  probe
  chk "a click on the title: zoom $(pv scale)" near "$(pv scale)" 1 0.01
  ok
}
# a drag outward from 100% resizes the window
r11() {
  local z0 c0 s
  tst R11
  s0
  zoom 40
  probe
  z0=$(pv size)
  mk
  MW=1 mouse drag view corner 0.85 0.8
  probe
  s=$(pv scale)
  chk "no scale row over 115%" has "scale: window $TW at 1[2-9][0-9]%"
  chk "zoom $(pv zoom)" ge "$(calc $(pv zoom) \* 100 / 1)" 115
  chk "Chrome's own window changed size" same "$(pv size)" "$z0"
  shot r11
  c0=$(page clicks)
  mouse click tile 0.4 0.5
  sleep 1
  probe
  chk "no page click in the bigger window" diff_ "$(page clicks)" "$c0"
  chk "the view moved to $(pv scale)" same "$(pv scale)" "$s"
  req "do=leave" 0.2
  wr "do=undo" "do: undo, " 3 0.3
  probe
  chk "zoom $(pv zoom) after undo" near "$(pv zoom)" 1 0.01
  ok
}
g_work() {
  url $EP 4
  f02
  f33
  r11
}
# Width down from the right side, then height down from the bottom (a window starts at its place's full height, so
# up is no test). A side's drag changes Chrome's real width or height; the scale stays and the other side stays put.
r27() {
  local x y w h a b c d s z
  tst R27
  s0
  zoom 40
  probe
  read x y w h <<<"$(vrect)"
  s=$(pv size)
  z=$(pv zoom)
  mk
  MW=1 mouse drag view rside $(fx $(calc $x + $w \* 0.8)) $(fy $(calc $y + $h / 2))
  waitfor "size: window $TW shown at" 4
  sleep 0.5
  probe
  read a b c d <<<"$(vrect)"
  chk "no side drag row" has "size: window $TW side drag to"
  chk "width $c, wanted about $(calc $w \* 0.8)" near "$c" "$(calc $w \* 0.8)" 6
  chk "height $d, was $h" near "$d" "$h" 2
  chk "left edge $a, was $x" near "$a" "$x" 2
  chk "scale $(pv zoom), was $z" same "$(pv zoom)" "$z"
  mk
  MW=1 mouse drag view bside $(fx $(calc $a + $c / 2)) $(fy $(calc $b + $d \* 0.8))
  waitfor "size: window $TW shown at" 4
  sleep 0.5
  probe
  read x y w h <<<"$(vrect)"
  chk "height $h, was $d: not 70 to 90% of it" ge "$h" "$(calc $d \* 0.7)"
  chk "height $h, was $d: not 70 to 90% of it" le "$h" "$(calc $d \* 0.9)"
  chk "width $w, was $c" near "$w" "$c" 2
  chk "top edge $y, was $b" near "$y" "$b" 2
  chk "Chrome's size stayed $s" diff_ "$(pv size)" "$s"
  shot r27
  local s2=$(pv size) up=$b uh=$d
  mk
  req "do=undo" 0.3
  waitfor "size: window $TW shown at" 4
  sleep 0.5
  probe
  read a b c d <<<"$(vrect)"
  chk "no undo row" has "undo: resize, window $TW back to"
  chk "undo: height $d, wanted $uh back" near "$d" "$uh" 6
  chk "undo: top edge $b, wanted $up" near "$b" "$up" 6
  chk "Chrome's size after undo $(pv size), still $s2" diff_ "$(pv size)" "$s2"
  print "BENCH R27 size $s to $s2, undo $(pv size), view ${x},${y} ${w}x${h}"
  ok
}
# The toolbar's lock holds a window's place, its size, the view and Arrange.
# each try says which part holds and offers Unlock; unlocked, a drag moves the window again
k01() {
  local x y w h a b c d z
  tst K01
  s0
  zoom 40
  probe
  read x y w h <<<"$(vrect)"
  z=$(pv zoom)
  mk
  mouse click view lock
  waitfor "lock: Pan and Zoom, Window Positions, Window Sizes, Arrange and Stack" 2
  chk "no lock row" has "lock: Pan and Zoom, Window Positions, Window Sizes, Arrange and Stack"
  mk
  MW=1 mouse drag view title $(fx $(calc $x + $w / 2 + 300)) $(fy $(calc $y + 40))
  sleep 0.6
  probe
  read a b c d <<<"$(vrect)"
  chk "no held row for a position" has "lock: Window Positions held"
  chk "no toast with Unlock" has "toast: Window positions are locked."
  chk "the window went to $a,$b from $x,$y" near "$a" "$x" 2
  chk "the window went to y $b from $y" near "$b" "$y" 2
  mk
  MW=1 mouse drag view corner $(fx $(calc $x + $w \* 1.2)) $(fy $(calc $y + $h \* 1.2))
  sleep 0.6
  probe
  read a b c d <<<"$(vrect)"
  chk "no held row for a size" has "lock: Window Sizes held"
  chk "width $c, was $w" near "$c" "$w" 2
  chk "scale $(pv zoom), was $z" same "$(pv zoom)" "$z"
  mk
  MW=1 mouse drag view empty 0.5 0.5
  sleep 0.6
  probe
  read a b c d <<<"$(vrect)"
  chk "no held row for the view" has "lock: Pan and Zoom held"
  chk "the view moved: window at $a,$b, was $x,$y" near "$a" "$x" 2
  mk
  mouse click view arrange
  sleep 0.8
  chk "no held row for Arrange" has "lock: Arrange and Stack held"
  chk "it arranged while locked" hasnt "arrange: "
  shot k01
  # All Windows and the four-finger tap keep the locked view
  mk
  mouse click view all
  sleep 0.8
  probe
  read a b c d <<<"$(vrect)"
  chk "All Windows moved the locked view: $a,$b ${c}x$d, was $x,$y ${w}x$h" near "$c" "$w" 2
  chk "no held row for All Windows" has "lock: Pan and Zoom held"
  mk
  req "do=fingers tap4" 0.8
  probe
  read a b c d <<<"$(vrect)"
  chk "the four-finger tap moved the locked view: ${c}x$d, was ${w}x$h" near "$c" "$w" 2
  chk "the tap went to the view of all" hasnt "fly: .*overview"
  mk
  mouse click view lock
  waitfor "lock: nothing" 2
  chk "no unlock row" has "lock: nothing"
  mk
  MW=1 mouse drag view title $(fx $(calc $x + $w / 2 + 120)) $(fy $(calc $y - 12))
  sleep 0.6
  probe
  read a b c d <<<"$(vrect)"
  chk "unlocked, the window did not move: $a, was $x" ge "$(calc $a - $x)" 60
  wr "do=undo" "do: undo, " 3 0.3
  ok
}
# In focus the toolbar comes out at the bottom edge and stays while the pointer is on the lock, on its arrow and in
# its menu.
b51() {
  tst B51
  infocus
  mouse move tile 0.5 0.9
  req "do=hand 0 14 20 past" 0.4
  waitfor "bars: up" 1
  chk "no bars at the bottom edge" has "bars: up"
  mk
  mouse move view lock
  sleep 1.8
  probe
  chk "the toolbar went with the pointer on the lock: $(pv toolbar)" same "$(pv toolbar)" 1.000
  mouse move view lockarrow
  sleep 0.4
  mouse click view lockarrow
  sleep 0.8
  shot b51
  press 125
  press 36
  sleep 0.8
  probe
  since | grep -E "bars: |lock: |out: |in: |do: mouse" >>$O/b51.txt
  chk "the lock menu changed nothing" has "lock: "
  chk "the toolbar went after the lock menu: $(pv toolbar)" same "$(pv toolbar)" 1.000
  chk "the bars went down" hasnt "bars: down"
  mouse move view lock
  sleep 1.5
  probe
  chk "the toolbar went after the menu, the pointer on the lock: $(pv toolbar)" same "$(pv toolbar)" 1.000
  mouse click view lockarrow
  sleep 0.6
  press 125
  press 36
  sleep 0.4
  req "do=leave" 0.3
  ok
}
g_sides() {
  url $EP 4
  r27
  k01
  b51
} # b51 last: it leaves the window in focus mode
# B53, (screenshot: the toolbar over Chrome's new-tab button, "it cannot be pressed"): over the window the toolbar
# stays away, also on the lock's spot, and the click is Chrome's.
# It comes out from the screen's bottom edge under it, takes a click, and goes once the pointer is back in the
# window far from it. Replaces B52, which wanted it 8 points away.
b53() {
  local x y w h
  tst B53
  s0
  local i
  for i in {1..24}; do
    probe
    [[ "$(pv toast)" == false ]] && break
    sleep 0.5
  done
  clickin 0.5 0.4
  probe
  read x y w h <<<"$(vrect)"
  chk "the toolbar shows with the pointer in the window: $(pv toolbar)" same "$(pv toolbar)" 0.000
  mk
  mouse move tile $(calc "(186 - $x) / $w") $(calc "($SH - 62 - $y) / $h")
  sleep 0.5
  probe
  chk "the toolbar came 8 points over it: $(pv toolbar)" same "$(pv toolbar)" 0.000
  mouse move tile $(calc "(186 - $x) / $w") $(calc "($SH - 40 - $y) / $h")
  sleep 0.5
  probe
  chk "the toolbar came with the pointer on its spot in the window: $(pv toolbar)" same "$(pv toolbar)" 0.000
  chk "the pointer is not in the window" same "$(pv inside)" "$TW"
  chk "the pointer came out onto a toolbar you cannot see" hasnt "out: window $TW why=bar"
  mouse move view below
  sleep 0.6
  probe
  chk "the toolbar did not come out at the bottom edge: $(pv toolbar)" same "$(pv toolbar)" 1.000
  mouse move view lock
  sleep 0.6
  probe
  chk "the toolbar went on the way up to the lock: $(pv toolbar)" same "$(pv toolbar)" 1.000
  mouse click view lock
  sleep 0.5
  chk "the lock took no click" has "lock: Pan and Zoom, Window Positions"
  mouse click view lock
  sleep 0.4
  clickin 0.5 0.4
  mouse move tile 0.5 0.3
  sleep 0.8
  probe
  chk "the toolbar stayed with the pointer far from it: $(pv toolbar)" same "$(pv toolbar)" 0.000
  shot b53
  ok
}
g_bars() {
  url $EP 4
  b53
}
# V: A real 60 fps video on this Mac, played in a tile at 100%. Glass frames
# should be 60 a second, as in Chrome on its own; the stage's longest stretch with no new picture and this app's CPU
# go with it.
vserve60() {
  mkdir -p $O/www
  [[ -f $O/www/v60.webm ]] || ffmpeg -v error -y -f lavfi -i "testsrc2=size=1280x720:rate=60:duration=30" -c:v libvpx -b:v 2M -an $O/www/v60.webm
  print '<title>ready</title><body style="margin:0;background:black" onkeydown="if(event.key==`f`)v.requestFullscreen()"><div title="a tooltip over the video"><video id=v src=v60.webm loop muted width=1280 height=720></video></div><script>v.onplay=()=>document.title="playing x";v.onpause=()=>document.title="stopped x";onclick=()=>v.play()</script>' >$O/www/v60.html
  python3 -m http.server 8973 --bind 127.0.0.1 --directory $O/www >/dev/null 2>&1 &
  VS=$!
  sleep 1
}
vmeter() {
  req "do=meter on" 0
  mk
  sleep ${1:-6}
  req "do=meter off" 0.5
  local f=$(since | grep -oE 'canvas: \[screen frames: [0-9]+ new' | grep -oE '[0-9]+' | tr '\n' ' ') g=$(since | grep -oE 'longest stretch without a new picture [0-9]+' | grep -oE '[0-9]+$' | sort -n | tail -1) c=$(since | grep -oE 'cpu=[0-9]+' | grep -oE '[0-9]+' | tr '\n' ' ')
  bm "$2" "glass frames a second: $f| longest stretch with no new stage picture ${g:-0} | cpu $c| captures switched $(since | grep -c 'capture: window') | $(since | grep -oE 'cpu by thread.*' | tail -1)"
}
g_video() {
  local i
  vserve60
  tst V01
  url http://127.0.0.1:8973/v60.html 3
  s0
  goin
  mouse click tile 0.9 0.95
  for i in {1..20}; do
    probe
    [[ "$(ptitle)" == playing* ]] && break
    sleep 0.3
  done
  chk "the video did not play: $(ptitle)" eval "[[ '$(ptitle)' == playing* ]]"
  mouse move tile 0.95 0.97
  sleep 1
  vmeter 6 "60 fps video in a tile, pointer still"
  ok
  tst V02
  mouse move tile 0.4 0.4
  sleep 2.5
  shot v02
  vmeter 6 "the same, a tooltip over it"
  ok
  tst V03
  mk
  req "do=key 3" 0
  sleep 4
  shot v03
  probe
  print "INFO V03 full screen: $(since | grep -E 'full screen|space:' | head -4 | tr '\n' ';')" | tee -a $RES
  ok
  kill $VS 2>/dev/null
}
# Group page: a video's own full screen on the hidden display. The canvas's own full screen never changes: no
# "space:" row with the canvas away. Needs a hidden display of your screen's shape (LIVE=1).
g_page() {
  local i n
  vserve60
  tst N01
  url http://127.0.0.1:8973/v60.html 3
  s0
  goin
  mouse click tile 0.9 0.95
  for i in {1..20}; do
    probe
    [[ "$(ptitle)" == playing* ]] && break
    sleep 0.3
  done
  chk "the video did not play: $(ptitle)" eval "[[ '$(ptitle)' == playing* ]]"
  mk
  press 3
  chk "no row that the page stays in full screen" waitfor "full screen: window $TW stays" 5
  chk "the window did not fill the hidden display" waitfor "full screen: window $TW fills" 5
  sleep 1
  shot n01
  chk "it was asked out" hasnt "asked out"
  chk "the canvas left the screen" hasnt "space: changed, canvas away"
  ok
  tst N02
  vmeter 5 "60 fps video in its own full screen"
  ok
  tst N03
  press 53
  chk "Escape: no row that it is out" waitfor "full screen: window $TW is out" 5
  chk "not back at its place" waitfor "stage: window $TW is at place" 6
  sleep 1
  probe
  shot n03
  chk "the canvas left the screen" hasnt "space: changed, canvas away"
  chk "size $(pv size) is not its own again" same "$(pv size)" 1704x1041
  ok
  kill $VS 2>/dev/null
}
# Group player: a player built as YouTube's is. Full screen is asked for a box around the video, from its own
# button, and a double-click on the video goes in and out. Groups pagequit and pagequit2 press Command-Q while it is
# in.
# full screen, once and twice. Chrome is out first, then the canvas, then the hidden displays: the order that keeps
# the window server alive.
vplayer() {
  vserve60
  print '<title>ready</title><style>body{margin:0;background:black}#p{position:relative;width:100vw;height:100vh;background:black}video{width:100%;height:100%}button{position:absolute;right:0;bottom:0;width:240px;height:120px}</style><div id=p><video id=v src=v60.webm loop muted autoplay></video><button id=b>full screen</button></div><script>const t=()=>document.fullscreenElement?document.exitFullscreen():p.requestFullscreen();v.onplay=()=>document.title="playing x";b.onclick=t;v.ondblclick=t;onkeydown=e=>{if(e.key=="f")t()};document.onfullscreenchange=()=>document.title="playing "+(document.fullscreenElement?"full":"out")+" "+innerWidth+"x"+innerHeight</script>' >$O/www/player.html
  local i
  url http://127.0.0.1:8973/player.html 3
  s0
  goin
  for i in {1..20}; do
    probe
    [[ "$(ptitle)" == playing* ]] && break
    sleep 0.3
  done
  chk "the video did not play: $(ptitle)" eval "[[ '$(ptitle)' == playing* ]]"
}
pagein() {
  chk "no row that the page stays in full screen" waitfor "full screen: window $TW stays" 5
  chk "the window did not fill the hidden display" waitfor "full screen: window $TW fills" 5
  sleep 0.5
  probe
  chk "the page does not know its full screen: $(ptitle)" eval "[[ '$(ptitle)' == 'playing full'* ]]"
  chk "it was asked out" hasnt "asked out"
  chk "the canvas left the screen" hasnt "space: changed, canvas away"
}
pageout() {
  chk "no row that it is out" waitfor "full screen: window $TW is out" 5
  chk "not back at its place" waitfor "stage: window $TW is at place" 6
  sleep 0.5
  probe
  chk "the page still thinks it is in full screen: $(ptitle)" eval "[[ '$(ptitle)' == 'playing out'* ]]"
  chk "the canvas left the screen" hasnt "space: changed, canvas away"
}
g_player() {
  tst N04
  vplayer
  mk
  mouse click tile 0.96 0.96
  pagein
  shot n04
  mk
  mouse click tile 0.96 0.96
  pageout
  ok
  tst N05
  mk
  mouse double tile 0.5 0.5
  pagein
  shot n05
  mk
  mouse double tile 0.5 0.5
  pageout
  shot n05b
  ok
  kill $VS 2>/dev/null
}
pagequit() { # $1 id, $2 how many Command-Q
  tst $1
  vplayer
  mk
  press 3
  pagein
  mk
  press 12 cmd
  (($2 > 1)) && press 12 cmd
  quitwait "quit: (out of full screen|full screen exit timed out|given up)"
  q_sigterm $1 "the key q in window $TW"
  chk "the quit did not wait for the page" has "quit: waits for a page's full screen"
  chk "no row that every page is out" has "full screen: every page is out"
  chk "given up" hasnt "quit: given up"
  chk "the canvas left its full screen before the page was out" eval "since | grep -E 'every page is out|quit: out of full screen' | head -1 | grep -q 'every page is out'"
  chk "Chukki still runs" same "$(pgrep -x Chukki | wc -l | tr -d ' ')" 0
  /bin/cp -f $LOG $O/$1.log
  quitted $TW
  kill $VS 2>/dev/null
  NOTW=1
  start --hooks
  ok
} # the start closes the test window the quit left open
g_pagequit() { pagequit N06 1; }
# out-reg-1: the close button must work in full screen, or the test's window stays open on your Mac
g_pageclose() {
  tst N09
  vplayer
  mk
  press 3
  pagein
  mk
  req "do=close" 0
  chk "the window in full screen did not close" waitfor "closed: window $TW" 8
  chk "the canvas left the screen" hasnt "space: changed, canvas away"
  has "closed: window $TW" && TW=
  kill $VS 2>/dev/null
  ok
}
# The real YouTube, in the test's own incognito window, nothing signed in and nothing accepted: f in, f out
g_youtube() {
  local i
  tst N11
  url "https://www.youtube.com/watch?v=aqz-KE-bpKQ" 5
  s0
  goin
  for i in {1..20}; do
    probe
    [[ "$(ptitle)" == *YouTube* ]] && break
    sleep 0.3
  done
  chk "no YouTube page: $(ptitle)" eval "[[ '$(ptitle)' == *YouTube* ]]"
  mk
  press 3
  chk "no row that the page stays in full screen" waitfor "full screen: window $TW stays" 5
  chk "the window did not fill the hidden display" waitfor "full screen: window $TW fills" 5
  sleep 1
  shot n11
  vmeter 5 "YouTube in its own full screen"
  chk "the canvas left the screen" hasnt "space: changed, canvas away"
  mk
  press 3
  chk "no row that it is out" waitfor "full screen: window $TW is out" 5
  chk "not back at its place" waitfor "stage: window $TW is at place" 6
  sleep 1
  probe
  shot n11b
  chk "size $(pv size) is not its own again" same "$(pv size)" 1704x1041
  ok
}
# Option-Tab out of a page's full screen: the page's way out 0.3 s later must not pull the view back into the
# window. It stays at all windows, the window has its own size again, and Option-Tab goes back in at 100%.
g_pageagain() {
  tst N12
  vplayer
  mk
  press 3
  pagein
  mk
  press 48 opt
  chk "no row that it is out" waitfor "full screen: window $TW is out" 8
  chk "not back at its place" waitfor "stage: window $TW is at place" 6
  sleep 1.5
  probe
  shot n12
  chk "the view is at $(pv scale), not at all windows" le "$(pv scale)" 0.6
  chk "size $(pv size) is not its own again" same "$(pv size)" 1704x1041
  press 48 opt
  sleep 2
  probe
  chk "back in: the view is at $(pv scale), not 100%" ge "$(pv scale)" 0.99
  kill $VS 2>/dev/null
  ok
}
# One push out at the edge is one way out: a landing spot one frame old, or cut to whole points, lay inside the
# window, so it came back in 8 ms later. 24 pushes at 3 speeds. A guard, no proof: the build without the goOut fix
# passed it too (0 of 24).
g_crossings() {
  tst N13
  s0
  zoom 90
  clickin
  local i d
  mk
  for i in 1 2 3; do
    mouse move tile 0.5 0.2 # at most 60 points past the edge: from further out do=hand refuses the way back
    for d in 12 11 13 12; do
      hand 0 -$d $((220 / d))
      hand 0 $d $((220 / d))
    done
    mouse move tile 0.9 0.5
    for d in 12 11 13 12; do
      hand $d 0 $((195 / d))
      hand -$d 0 $((195 / d))
    done
  done
  chk "$(cnt "out: window $TW why=edge") ways out, not 24" same "$(cnt "out: window $TW why=edge")" 24
  chk "$(cnt "back in: window $TW") ways in, not 24" same "$(cnt "back in: window $TW")" 24
  ok
}
# Group apart: what makes windows or small windows of its own. Each window made here is incognito and closes itself.
g_tabout() {
  local w
  tst C13
  chk "the page is not served" sserve
  print '<title>home</title><body style="margin:0;height:100vh;background:#357" onclick="window.open(`t.html`);document.title=`opened`">click' >$O/www/a.html
  print '<title>apart</title><body style="background:#573">this closes itself<script>setTimeout(()=>close(),14000)</script>' >$O/www/t.html
  url http://127.0.0.1:8974/a.html 2
  s0
  goin
  mouse click tile 0.6 0.6
  want apart "the page's click opened no tab"
  shot c13a
  mouse move tile 0.016 0.184
  sleep 1
  mk
  MW=2 mouse drag tile 0.04 0.184 0.3 0.4 0.5 0.6
  chk "the tab dragged out got no tile" waitfor 'new: window [0-9]+ from Chrome' 6
  sleep 2.5
  w=$(since | grep -oE 'new: window [0-9]+ from Chrome' | tail -1 | grep -oE '[0-9]+')
  probe
  chk "the canvas is off the screen" same "$(pv space)" true
  chk "the dragged tab's window $w is not the one in focus: $(pv focus)" same "$(pv focus)" "$w"
  shot c13
  chk "its window did not close" waitfor 'closed: window [0-9]+' 16
  want opened "the first window does not show its own tab"
  ok
  kill $SS 2>/dev/null
}
# A minimized window keeps its last picture, so its part of the stage holds nothing then. green: how much greener
# than red the middle of a picture of the canvas is.
green() {
  local i
  for i in {1..30}; do
    sips -g pixelWidth $1 2>/dev/null | grep -q "pixelWidth: [0-9]" && break
    sleep 0.1
  done
  sips -s format bmp $1 --out $O/px.bmp >/dev/null
  python3 -I -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); o,=struct.unpack("<I",d[10:14]); w,h=struct.unpack("<ii",d[18:26]); n=struct.unpack("<H",d[28:30])[0]//8; i=o+abs(h)//2*((w*n+3)//4*4)+w//2*n; print(d[i+1]-d[i+2])' $O/px.bmp
}
g_minpic() {
  tst C17
  chk "the page is not served" sserve
  print '<title>green</title><body style="background:#0b4">' >$O/www/m.html
  url http://127.0.0.1:8974/m.html 2
  s0
  goin
  shot c17a
  chk "the page is not green at first: $(green $D/shots/c17a.png)" ge "$(green $D/shots/c17a.png)" 60
  mk
  press 46 cmd
  waitfor "in: window $TW was minimized" 4
  sleep 1.5
  shot c17
  chk "the minimized window's picture is gone: $(green $D/shots/c17.png)" ge "$(green $D/shots/c17.png)" 20
  mouse click view middle
  chk "it did not come back" waitfor "paused: click on window $TW \(minimized\)" 5
  ok
  kill $SS 2>/dev/null
}
# Protected video: Google's public Widevine test film, no account. The title says the key system once it plays. lit:
# the brightest of 64 points of a picture's middle. macOS gives every capture a black picture of protected video, so
# its light is a bench row only: the same film with no protection must show.
lit() {
  local i
  for i in {1..30}; do
    [[ -s $1 ]] && break
    sleep 0.1
  done
  sips -s format bmp $1 --out $O/px.bmp >/dev/null
  python3 -I -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); o,=struct.unpack("<I",d[10:14]); w,h=struct.unpack("<ii",d[18:26]); h=abs(h); n=struct.unpack("<H",d[28:30])[0]//8; r=(w*n+3)//4*4; print(max(max(d[o+(h//4+h//2*y//8)*r+(w//4+w//2*x//8)*n:][:3]) for y in range(8) for x in range(8)))' $O/px.bmp
}
g_drm() {
  tst C18
  chk "the page is not served" sserve
  cat >$O/www/drm.html <<'HTML'
<title>loading</title><style>body{margin:0;background:#000;overflow:hidden}#p,video{width:100vw;height:100vh}</style><div id=p><video id=v muted autoplay loop></video></div>
<script src="https://cdn.jsdelivr.net/npm/shaka-player@4.11.2/dist/shaka-player.compiled.js"></script><script>
onkeydown=e=>{if(e.key=='f')document.fullscreenElement?document.exitFullscreen():p.requestFullscreen()};
(async()=>{try{const s=new shaka.Player();await s.attach(v);const c=location.search=='?clear';s.configure({drm:{servers:{'com.widevine.alpha':'https://cwip-shaka-proxy.appspot.com/no_auth'}}});await s.load('https://storage.googleapis.com/shaka-demo-assets/angel-one'+(c?'':'-widevine')+'/dash.mpd');
setInterval(()=>{if(v.currentTime>2&&(c||v.mediaKeys))document.title='playing '+(document.fullscreenElement?'full ':'out ')+(c?'clear':s.keySystem())},300)}catch(e){document.title='error '+(e.code||e)}})()</script>
HTML
  url http://127.0.0.1:8974/drm.html 4
  s0
  goin
  want 'playing out com.widevine.alpha' "the protected film does not play" 12
  sleep 3
  mk
  req "do=meter on" 0
  sleep 4
  req "do=meter off" 0.5
  shot c18
  bm "protected film" "$(since | grep -oE 'canvas: .screen frames: [0-9]+ new, [0-9]+ idle, [0-9]+ not sent; longest stretch without a new picture [0-9]+' | sed 's/canvas: .screen frames: //' | tr '\n' '|')"
  mk
  press 3
  pagein
  sleep 2
  shot c18f
  bm "protected film, light in the tile and in full screen" "$(lit $D/shots/c18.png) $(lit $D/shots/c18f.png)"
  mk
  press 3
  pageout
  req "do=url http://127.0.0.1:8974/drm.html?clear" 4
  want 'playing out clear*' "the film with no protection does not play" 12
  sleep 1
  shot c18c
  chk "the film with no protection is black: $(lit $D/shots/c18c.png)" ge "$(lit $D/shots/c18c.png)" 40
  ok
  kill $SS 2>/dev/null
}
# A protected film plays in a plain window, moved out of Chukki. C19: you are told, for the protected film only.
# C20: out to the desktop, in macOS's full screen there, and back at its spot.
wfull() { swift -e 'import AppKit; let w = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID('$1')) as? [[String: Any]])?.first, b = w?[kCGWindowBounds as String] as? [String: Double] ?? [:], s = CGDisplayBounds(CGMainDisplayID()); let x = b["X"] ?? -9999, up = w?[kCGWindowIsOnscreen as String] as? Bool == true; print(up ? (b["Width"] == Double(s.width) && b["Y"]! + b["Height"]! == Double(s.height) ? "full" : s.contains(CGPoint(x: x + b["Width"]! / 2, y: b["Y"]! + b["Height"]! / 2)) ? "desktop" : "elsewhere") : "away")' 2>/dev/null | tail -1; }
g_moveout() {
  local w=$TW i
  tst C19
  chk "the page is not served" sserve
  cat >$O/www/film.html <<'HTML'
<title>loading</title><style>body{margin:0;background:#334;overflow:hidden}video{width:80vw;height:80vh;background:#000}</style><video id=v muted autoplay loop></video>
<script src="https://cdn.jsdelivr.net/npm/shaka-player@4.11.2/dist/shaka-player.compiled.js"></script><script>
onkeydown=e=>{if(e.key=='m'){v.muted=false;v.volume=.02}};
(async()=>{try{const s=new shaka.Player();await s.attach(v);const c=location.search=='?clear';s.configure({drm:{servers:{'com.widevine.alpha':'https://cwip-shaka-proxy.appspot.com/no_auth'}}});await s.load('https://storage.googleapis.com/shaka-demo-assets/angel-one'+(c?'':'-widevine')+'/dash.mpd');
setInterval(()=>{if(v.currentTime>1)document.title='playing '+(v.muted?'muted ':'sound ')+(c?'clear':s.keySystem())},300)}catch(e){document.title='error '+(e.code||e)}})()</script>
HTML
  url 'http://127.0.0.1:8974/film.html?clear' 4
  s0
  goin
  want 'playing muted clear' "the film does not play" 12
  mouse click tile 0.5 0.5
  press 46
  want 'playing sound clear – Audio playing' "no sound"
  chk "Chrome says no sound" waitfor "media: window $w audio" 8
  sleep 12
  chk "told of a film with no protection" hasnt "protected: window"
  mk
  req "do=url http://127.0.0.1:8974/film.html" 4
  want 'playing muted com.widevine.alpha' "the protected film does not play" 12
  mouse click tile 0.5 0.5
  press 46
  want 'playing sound com.widevine.alpha – Audio playing' "no sound"
  chk "not told of the protected film" waitfor "protected: window $w" 20
  sleep 0.5
  shot c19
  chk "no toast" has "toast: Protected video needs your desktop screen"
  ok
  tst C20
  req "do=menuitem moveOut" 0.2
  chk "it is still a tile" waitfor "moved out: window $w to" 5
  sleep 2
  shot c20
  chk "the window is $(wfull $w), not on the desktop" same "$(wfull $w)" desktop
  sleep 4
  chk "it came back by itself" hasnt "new: window $w"
  req "do=outfull on" 3.5
  chk "in full screen it is $(wfull $w)" same "$(wfull $w)" full
  sleep 2
  chk "asked out of its full screen: $(wfull $w)" same "$(wfull $w)" full
  req "do=outfull off" 3
  mk
  req "do=menuitem bringBack" 0
  chk "no tile again" waitfor "new: window $w" 8
  chk "it did not reach its place" waitfor "stage: window $w is at place" 10
  sleep 2
  tw
  shot c20b
  chk "the test window is $TW, not $w" same "$TW" "$w"
  probe
  chk "the page is $(ptitle)" eval "[[ '$(ptitle)' == 'playing sound'* ]]"
  ok
  # C21: its spot on the canvas says where it is; one click there brings it back to that spot
  tst C21
  probe
  local at=$(pv view)
  req "do=menuitem moveOut" 0.2
  chk "it did not go" waitfor "moved out: window $w to" 5
  sleep 1.5
  open $APP
  chk "the canvas did not come" waitfor "space: changed, canvas shown" 5
  sleep 1
  shot c21
  mk
  mouse click view out
  chk "the click did not ask it back" waitfor "moved out: 1 asked back" 3
  chk "it did not come in its mark" waitfor "new: window $w took over its placeholder" 8
  waitfor "stage: window $w is at place" 8
  sleep 1.5
  tw
  probe
  shot c21b
  chk "the test window is $TW, not $w" same "$TW" "$w"
  chk "it is at $(pv view), it was at $at" same "$(pv view)" "$at"
  chk "a new window opened" hasnt "open: profile"
  ok
  kill $SS 2>/dev/null
}
# Meet's small window must show on the canvas, over any window. C22: it shows, a click in its picture is a click in
# it, it stays when you go to another window, and it goes when it closes.
g_pips() {
  local w
  tst C22
  chk "the page is not served" sserve
  print '<title>none</title><body style="margin:0;height:100vh;background:#dde"><script>let w,n=0;onclick=async()=>{try{w=await documentPictureInPicture.requestWindow({width:300,height:390});w.document.body.style.background="#c84";w.document.body.innerHTML="<h1>small</h1>";w.document.documentElement.onclick=()=>{document.title="pressed "+(++n);if(n==2)w.close()};document.title="open"}catch(e){document.title="no "+e.message}}</script>' >$O/www/small.html
  url http://127.0.0.1:8974/small.html 4
  w=$TW
  s0
  goin
  mk
  mouse click tile 0.3 0.4
  want 'open*' "no small window"
  chk "it is not on the canvas" waitfor "pip: window [0-9]+ .* shown on the canvas" 10
  chk "its picture is not there" waitfor "mini: shows window" 4
  sleep 1
  shot c22
  mk
  s0
  mouse click view mini
  want 'pressed 1*' "the click did not reach it"
  sleep 0.5
  chk "macOS left the canvas" hasnt "space: changed, canvas away"
  mk
  openmore 1
  sleep 2
  shot c22b
  chk "it went when you went to another window" hasnt "mini: gone"
  s0
  mouse click view mini
  chk "it did not go when it closed" waitfor "pip: window [0-9]+ is gone from the canvas" 6
  chk "macOS left the canvas" hasnt "space: changed, canvas away"
  ok
  kill $SS 2>/dev/null
}
# More windows than live ones. C23: a waiting window keeps its title, has no words about power in its strip, and
# Chrome draws it again for a new picture every 30 s; one click makes it live.
g_saver() {
  local w n=$(pv places)
  tst C23
  chk "the page is not served" sserve
  print '<title>drawn 0</title><body style="margin:0;font:120px system-ui"><p id=o></p><script>let n=0;document.onvisibilitychange=()=>{if(!document.hidden){n++;document.title="drawn "+n;o.textContent=n;document.body.style.background=["#fc8","#8cf","#8f8"][n%3]}}</script>' >$O/www/saver.html
  url http://127.0.0.1:8974/saver.html 3
  w=$TW
  openmore $((${n:-2} + 1))
  req "do=leave" 0.3
  mouse click view all
  sleep 1.5
  probe
  chk "no window waits: shared $(pv shared)" ge "$(pv shared)" 1
  shot c23
  mk
  chk "no new picture in 45 s" waitfor "saver: window $w has a new picture" 45
  chk "Chrome did not draw it" test "$(wtitle $w)" != "drawn 0"
  sleep 1
  shot c23b
  chk "it did not go back to its place" hasnt "stage: window $w did not"
  ok
  kill $SS 2>/dev/null
}
# C32: a window that waits gets a full-size picture within seconds while you see all windows, not one as small as
# its tile; zoomed in it is then sharp.
g_sharp() {
  local m0 n=$(pv places)
  tst C32
  openmore 1
  m0=$(lines)
  openmore ${n:-2}
  req "do=leave" 0.3
  mouse click view all
  M=$m0
  chk "no full-size picture" waitfor "saver: window [0-9]+ has a new picture, [23][0-9]{3}x" 12
  probe
  chk "no window waits: shared $(pv shared)" ge "$(pv shared)" 1
  sleep 0.5
  shot c32
  zoom 100
  sleep 1
  shot c32b
  ok
}
# C34: a notification's cross sends it away, on the canvas and over a window you are in. C35: a tap out of a window
# right after the way in raises no "isn't ready for typing" message.
g_dismiss() {
  tst C34
  s0
  mouse click view all
  sleep 1
  wr "do=toast That window is still opening." "do: toast shown" 3 0.6
  shot c34
  mk
  mouse click view toastx
  sleep 0.8
  probe
  chk "its cross did not send it away" has "toast: dismissed"
  chk "it is still there" same "$(pv toast)" false
  s0
  goin
  wr "do=toast hello" "do: toast shown" 3 0.6
  shot c34b
  mk
  mouse click view toastx
  sleep 0.8
  probe
  chk "over a window its cross did not work" has "toast: dismissed"
  chk "it is still there over a window" same "$(pv toast)" false
  ok
  tst C35
  mouse click view all
  sleep 1
  mk
  req "do=go $TW" 0.6
  press 48 opt
  sleep 3
  chk "a complaint about a window you left" hasnt "isn't ready for typing"
  mk
  req "do=go $TW" 3
  chk "no keyboard in the window" hasnt "isn't ready for typing"
  ok
}
# C24: a close of the window that fills the view, near full and in focus, goes to all windows.
g_closeall() {
  local w
  tst C24
  openmore 1
  w=$TW
  s0
  goin
  mk
  req "do=close $w" 0
  chk "near full: the view stayed" waitfor "close: window $w filled the view, to all windows" 4
  sleep 1.5
  probe
  chk "near full: still zoomed in, $(pv scale)" le "$(pv scale)" 0.7
  shot c24
  LEFT=(${LEFT:#$w})
  openmore 1
  w=$TW
  req "do=menuitem focus" 1.5
  mk
  req "do=close $w" 0
  chk "in focus: the view stayed" waitfor "close: window $w filled the view, to all windows" 4
  sleep 1.5
  probe
  chk "in focus: still zoomed in, $(pv scale)" le "$(pv scale)" 0.7
  shot c24b
  LEFT=(${LEFT:#$w})
  ok
}
# C25: a page with sound shows the bar beside the map (wide on the canvas, cover and key only beside a window in the
# middle, a card under the pointer); its key stops the sound and it goes with the window. C25's page is a player (a
# quiet audio file), so media keys reach it; C31's only makes sound.
# the shelf: every widget on one line, the first 16 points from the corner, 8 between
shelved() { pv shelf | tr '/' '\n' | awk -F, -v w=$SW 'BEGIN {x = w - 16} {if ($2 != 16 || $1 + $3 != x) bad = 1; x = $1 - 8; n++} END {exit !(n > 0 && !bad)}'; }
g_playbar() {
  local w x y W H
  tst C25
  chk "the page is not served" sserve
  cat >$O/www/song.html <<'HTML'
<title>ready</title><body style="margin:0;height:100vh;background:white"><script>
const r=8000,n=r*20,d=new DataView(new ArrayBuffer(44+n*2)),t=(o,x)=>[...x].forEach((c,i)=>d.setUint8(o+i,c.charCodeAt(0))),u=(o,v)=>d.setUint32(o,v,true);
t(0,'RIFF');u(4,36+n*2);t(8,'WAVEfmt ');u(16,16);u(20,65537);u(24,r);u(28,r*2);u(32,1048578);t(36,'data');u(40,n*2);for(let i=0;i<n;i++)d.setInt16(44+i*2,130*Math.sin(i*.345),true);
const a=new Audio(URL.createObjectURL(new Blob([d],{type:'audio/wav'})));a.loop=true;a.onplay=()=>document.title='song on';a.onpause=()=>document.title='song off';onclick=()=>a.paused&&a.play();onkeydown=e=>e.key=='p'&&a.pause()</script>
HTML
  url http://127.0.0.1:8974/song.html 4
  w=$TW
  want 'ready*' "the page did not load"
  s0
  goin
  mk
  mouse click tile 0.3 0.3
  want 'song on*' "the click did not reach the page"
  chk "no sound seen" waitfor "media: window $w audio" 14
  sleep 1
  req "do=leave" 0.3
  mouse click view all
  sleep 1.5
  probe
  shot c25a
  read x y W H <<<"$(pv play | tr ',' ' ')"
  chk "no bar: $(pv play)" ge "${W:-0}" 100
  chk "it is not on the shelf, 8 points from the map: $(pv shelf)" shelved
  chk "its height is $H" same "$H" 36
  chk "it is another window's: $(pv playtile)" same "$(pv playtile)" "$w"
  mouse move view playcover
  sleep 1
  probe
  shot c25b
  chk "it did not open: $(pv play)" same "$(pv play | cut -d, -f2-)" "16,321,124"
  chk "the open card left its place: $(pv shelf)" shelved
  mk
  mouse click view playkey
  want 'song off*' "its key did not stop the page"
  chk "the stop was not seen" waitfor "media: window $w quiet" 8
  sleep 1
  probe
  chk "a stopped page's bar went" ge "$(pv playalpha)" 0.9
  shot c25c
  mk
  mouse click view playkey
  want 'song on*' "its key did not play again"
  chk "the sound was not seen again" waitfor "media: window $w audio" 12
  mouse move view 0.5 0.6
  sleep 1
  probe
  chk "it stayed open: $(pv play)" eval "[[ '$(pv play)' == *,36 ]]"
  s0
  sleep 1
  mouse move view plus
  sleep 1.2
  probe
  shot c25d
  chk "beside a window in the middle it is $(pv play)" same "$(pv play | cut -d, -f2-)" "16,88,36"
  mk
  mouse click view playcover
  sleep 1
  chk "a click on the cover did not go to its window: $(pv focus)" same "$(
    probe
    pv focus
  )" "$w"
  ok
  # A song paused on its page left the bar, while macOS's own controls keep it. C33: it stays, with play on its
  # key, and the key plays it again
  tst C33
  s0
  goin
  mouse click tile 0.6 0.6
  sleep 11
  mk
  press 35
  want 'song off*' "the page did not pause itself"
  chk "the stop was not seen" waitfor "media: window $w quiet" 14
  req "do=leave" 0.3
  mouse click view all
  sleep 3
  probe
  chk "the bar left: $(pv play)" eval "[[ $(pv playalpha) -ge 0.9 && '$(pv playtile)' == $w && $(pv playon) == false ]]"
  shot c33
  mouse move view playcover
  sleep 0.8
  mk
  mouse click view playkey
  want 'song on*' "its key did not play it"
  chk "the sound was not seen" waitfor "media: window $w audio" 12
  mouse move view 0.5 0.6
  sleep 1
  ok
  # C41: the map opens and the music moves along, 8 points beside it; in focus both come out at the bottom edge
  # and go again
  tst C41
  probe
  chk "at rest: $(pv shelf)" shelved
  shot c41
  mouse move view mapblock
  sleep 1
  probe
  chk "the map did not open" ge "$(pv mapopen)" 0.99
  chk "with the map open: $(pv shelf)" shelved
  shot c41b
  mouse move view empty
  sleep 1
  probe
  chk "the map stayed open" le "$(pv mapopen)" 0.01
  chk "back at rest: $(pv shelf)" shelved
  local song=$w
  infocus
  w=$song
  mouse move tile 0.5 0.9
  probe
  chk "in focus the bar is over the page" le "$(pv playalpha)" 0.01
  mk
  req "do=hand 0 14 20 past" 0.4
  waitfor "bars: up" 1
  sleep 0.5
  probe
  chk "the bottom edge did not bring them" eval 'ge "$(pv playalpha)" 1 && ge "$(pv toolbar)" 1 && ge "$(pv map)" 1'
  chk "in focus: $(pv shelf)" shelved
  shot c41c
  mouse move view playcover
  sleep 1
  probe
  chk "in focus it did not open: $(pv play)" same "$(pv play | cut -d, -f3-)" "321,124"
  shot c41d
  goin
  sleep 2.5
  probe
  chk "they stayed over the page" le "$(pv playalpha)" 0.01
  s0
  ok
  # C31: the song pauses, a page that is no player sounds, and a press on its pause key starts the song: the song
  # must be quiet again by itself, and the key goes off
  tst C31
  local v
  mouse click view all
  sleep 1
  mouse move view playcover
  sleep 0.8
  mk
  mouse click view playkey
  chk "the song did not stop" waitfor "media: window $w quiet" 8
  openmore 1
  v=$TW
  chk "no second window" diff_ "$v" "$w"
  chk "its page did not load" url "$MINI" 4
  s0
  goin
  mk
  mouse click tile 0.3 0.3
  chk "no sound of its own" waitfor "media: window $v audio" 14
  sleep 1
  req "do=leave" 0.3
  mouse click view all
  sleep 1.5
  probe
  chk "the bar is for $(pv playtile)" same "$(pv playtile)" "$v"
  mouse move view playcover
  sleep 0.8
  mk
  mouse click view playkey
  chk "the key stopped nothing and nobody saw it" waitfor "play: the key was not for window $v, window $w gets it back" 12
  chk "the song plays on" waitfor "media: window $w quiet" 8
  sleep 1
  shot c31
  ok
  kill $SS 2>/dev/null
  wait $SS 2>/dev/null
}
# C42: the clock on the toolbar's line keeps its rules (X44, Z21) and the map its own (T12, T09), in the launch of
# the shelf's rows
g_clock() {
  local b
  tst C42
  s0
  zoom 85
  probe
  chk "clock $(pv clock) at 85%" near "$(pv clock)" 1 0.01
  shot c42
  zoom 95
  probe
  chk "clock $(pv clock) at 95%" near "$(pv clock)" 0 0.01
  zoom 85
  goin
  probe
  chk "clock $(pv clock) in a window" near "$(pv clock)" 0 0.01
  s0
  zoom 85
  req "do=toast hi" 0.6
  probe
  chk "clock $(pv clock) with a toast" near "$(pv clock)" 0 0.01
  toastgone
  infocus
  probe
  chk "a clock over the page" same "$(pv clock)" 0.0
  b=$(pv clockturns)
  press 48 opt
  sleep 1
  probe
  chk "the clock changed its mind $(($(pv clockturns) - b)) times" le $(($(pv clockturns) - b)) 1
  shot c42b
  s0
  mouse move view empty
  sleep 0.8
  probe
  chk "the map is open with no pointer on it" same "$(pv mapopen)" 0.000
  mk
  mouse click view readout
  chk "the readout did nothing" waitfor "map: the zoom readout, fit all" 3
  ok
}
# C37: a plain drag over empty canvas selects and starts anew, Shift adds, Command turns over, Option moves the
# view, a drag of one selected window moves them all
g_boxes() {
  local a z n
  tst C37
  openmore 1
  s0
  mouse click view all
  sleep 1
  probe
  z=$(pv scale)
  a=$(pv offset)
  mk
  mouse drag view empty 0.98 0.02
  probe
  n=$(pv picks)
  chk "a plain drag selected $n" ge "$n" 1
  chk "the view moved" same "$(pv scale) $(pv offset)" "$z $a"
  chk "a window moved" hasnt "move: "
  shot c37
  mouse drag view empty 0.98 0.02 cmd
  probe
  chk "Command did not turn them over: $(pv picks)" same "$(pv picks)" 0
  mouse drag view empty 0.98 0.02
  mouse drag view empty 0.98 0.02 shift
  probe
  chk "Shift did not keep $n: $(pv picks)" same "$(pv picks)" "$n"
  press 53
  probe
  chk "Escape kept $(pv picks)" same "$(pv picks)" 0
  a=$(pv offset)
  MW=1.2 mouse drag view empty 0.5 0.5 opt
  sleep 1
  probe
  chk "an Option-drag selected $(pv picks)" same "$(pv picks)" 0
  chk "an Option-drag left the view at $a" diff_ "$(pv offset)" "$a"
  shot c37b
  s0
  ok
}
# C36: the song sounds and the bars move; paused, they come down and nothing is drawn; the song's page is C25's,
# left playing
# The first click in a window that is not Chrome's key window only makes it the key one, as on the Mac's own screen:
# a second one then
playon() {
  mk
  mouse click tile 0.3 0.3
  titled 'song on*' 2 || mouse click tile 0.4 0.4
  want 'song on*' "two clicks did not reach the page"
}
g_eq() {
  local w a b c0 c1 t
  tst C36
  chk "the page is not served" sserve
  url http://127.0.0.1:8974/song.html 4
  w=$TW
  s0
  goin
  playon
  chk "no sound seen in 3 s" waitfor "media: window $w audio" 3
  mk
  req "do=leave" 0.3
  mouse click view all
  chk "the equalizer did not start" waitfor "eq: on" 2
  sleep 1.5
  probe
  a=$(pv eq)
  sleep 4
  probe
  b=$(pv eq)
  print "INFO C36 small bars: $(((b - a) / 4)) frames a second" >>$O/results.txt
  chk "the small bars are not drawn 120 times a second: $(((b - a) / 4))" ge $((b - a)) 440
  chk "the bars are flat: $(pv loud)" ge "$(pv loud)" 0.3
  shot c36
  t=$(pgrep -x Chukki)
  c0=$(ps -o time= -p $t)
  sleep 6
  c1=$(ps -o time= -p $t)
  print "INFO C36 small bars: cpu time $c0 to $c1 in 6 s" >>$O/results.txt
  mouse move view playcover
  sleep 1
  probe
  a=$(pv eq)
  c0=$(ps -o time= -p $t)
  sleep 6
  probe
  b=$(pv eq)
  c1=$(ps -o time= -p $t)
  print "INFO C36 open card: cpu time $c0 to $c1 in 6 s, $(((b - a) / 6)) frames a second" >>$O/results.txt
  shot c36b
  mk
  mouse click view playkey
  want 'song off*' "its key did not stop the page"
  chk "it did not go off" waitfor "eq: off" 8
  sleep 3.5
  probe
  a=$(pv eq)
  c0=$(ps -o time= -p $t)
  sleep 4
  probe
  chk "it is still drawn after the song stopped" same "$(pv eq)" "$a"
  c1=$(ps -o time= -p $t)
  print "INFO C36 paused: cpu time $c0 to $c1 in 4 s, $(pv mem)" >>$O/results.txt
  shot c36c
  ok
  kill $SS 2>/dev/null
  wait $SS 2>/dev/null
}
# C39: each look shows at once while the song plays, at 120 frames a second, with what it costs this app and the
# window server; C40: each switch acts at once, and the bar changes its size with it
cputime() { ps -o time= -p $1 | awk '{n = split($1, a, ":"); print a[n] + 60 * a[n - 1] + (n > 2 ? 3600 * a[n - 2] : 0)}'; }
lookcost() {
  cost "$1"
  chk "$1 is not drawn 120 times a second: $COSTF" ge $COSTF 110
}
cost() {
  local t=$(pgrep -x Chukki) ws=$(pgrep -x WindowServer) a b c d e f
  probe
  a=$(pv eq)
  c=$(cputime $t)
  e=$(cputime $ws)
  sleep 3
  probe
  b=$(pv eq)
  d=$(cputime $t)
  f=$(cputime $ws)
  print "INFO C39 $1: $(((b - a) / 3)) frames a second, app $(calc "($d - $c) / 3 * 100")%, window server $(calc "($f - $e) / 3 * 100")% of a core" >>$O/results.txt
  COSTF=$(((b - a) / 3))
}
g_eqlooks() {
  local w l
  tst C39
  chk "the page is not served" sserve
  cat >$O/www/tune.html <<'HTML'
<title>ready</title><body style="margin:0;height:100vh;background:#234"><script>
const r=16000,n=r*16,d=new DataView(new ArrayBuffer(44+n*2)),t=(o,x)=>[...x].forEach((c,i)=>d.setUint8(o+i,c.charCodeAt(0))),u=(o,v)=>d.setUint32(o,v,true);
t(0,'RIFF');u(4,36+n*2);t(8,'WAVEfmt ');u(16,16);u(20,65537);u(24,r);u(28,r*2);u(32,1048578);t(36,'data');u(40,n*2);
const C=[[220,277,330],[196,247,294],[175,220,262],[165,208,247]];for(let i=0;i<n;i++){const s=i/r,b=s*2%1,c=C[Math.floor(s/2)%4],q=s*8%1;let v=.5*Math.sin(2*Math.PI*(50+60*Math.exp(-30*b))*b)*Math.exp(-7*b)+.12*Math.sin(2*Math.PI*c[0]/2*s);c.forEach((f,k)=>{for(let h=1;h<6;h++)v+=.07/h*Math.sin(2*Math.PI*f*h*s+k)});v+=.09*Math.exp(-5*q)*Math.sin(2*Math.PI*c[Math.floor(s*8)%3]*4*s)+.05*Math.exp(-25*q)*(Math.random()*2-1);d.setInt16(44+i*2,900*v,true)}
const a=new Audio(URL.createObjectURL(new Blob([d],{type:'audio/wav'})));a.loop=true;a.onplay=()=>document.title='song on';a.onpause=()=>document.title='song off';onclick=()=>a.paused&&a.play()</script>
HTML
  url http://127.0.0.1:8974/tune.html 4
  w=$TW
  s0
  goin
  playon
  chk "no sound seen in 5 s" waitfor "media: window $w audio" 5
  mk
  req "do=leave" 0.3
  mouse click view all
  chk "the equalizer did not start" waitfor "eq: on" 2
  sleep 1.5
  probe
  chk "the bar shows another window: $(pv playtile)" same "$(pv playtile)" $w
  req "eqLook=Lamps" 0.5
  for l in Halo Tide Record Bars; do
    req "eqSmall=$l" 0.5
    probe
    chk "the small bar does not show $l: $(pv eqlook)" same "$(pv eqlook)" "Lamps/$l"
    lookcost "small $l"
    shot c39-small-$l
  done
  mouse move view playcover
  sleep 1
  req "equalizer=false" 1
  cost "card open, no equalizer"
  req "equalizer=true" 1
  cost "card open, Lamps"
  for l in Scope Mirror Ribbons Hills Ridges Halftone Beads Lamps; do
    req "eqLook=$l" 0.5
    probe
    chk "the card does not show $l: $(pv eqlook)" same "$(pv eqlook)" "$l/Bars"
    lookcost "$l"
    shot c39-$l
  done
  ok
  tst C40
  mk
  req "eqLook=Mirror" 0.3
  req "equalizer=false" 1
  chk "the equalizer did not go off" waitfor "eq: off" 2
  probe
  chk "without it the card is $(pv play)" same "$(pv play | cut -d, -f3,4)" "321,124"
  shot c40
  req "equalizer=true" 1
  chk "it did not come back" waitfor "eq: on" 2
  probe
  chk "with it the card is $(pv play)" same "$(pv play | cut -d, -f3,4)" "321,124"
  for l in Aurora Sunset Ink Cover; do
    req "eqColours=$l" 0.6
    shot c40-$l
  done
  req "eqColours=Cover" 0.3
  mouse move view empty
  sleep 1
  req "eqSmall=Halo" 0.8
  probe
  chk "a halo takes the place of the bars: $(pv play)" eval '(( $(pv play | cut -d, -f3) < 200 ))'
  mk
  req "playBar=false" 1
  probe
  chk "the bar did not go" same "$(pv play)" nil
  req "playBar=true" 1
  probe
  chk "the bar did not come back" eval '[[ $(pv play) != nil ]]'
  req "eqSmall=Bars" 0.3
  req "saverEvery=15" 0.2
  req "saverEvery=7" 0.2
  chk "a time that is none was taken" has "saverEvery=7 refused"
  req "saverEvery=30" 0.2
  req "open=settings music" 1.5
  shot c40-settings
  req "equalizer=false" 0.8
  shot c40-settings-off
  req "equalizer=true" 0.5
  req "open=settings canvas" 1
  shot c40-canvas
  press 13 cmd
  sleep 0.5
  ok
  kill $SS 2>/dev/null
  wait $SS 2>/dev/null
}
# C38: the player's words and cover are found in a page with YouTube Music's own names; and what it costs Chrome to
# have its page read, on a page that changes 10 times a second
chromecpu() { ps -axo time=,command= | awk '/Google Chrome/ {n = split($1, a, ":"); s += a[n] + 60 * a[n - 1] + 3600 * a[n - 2]} END {printf "%.2f", s}'; }
chromemem() { ps -axo rss=,command= | awk '/Google Chrome/ {s += $1} END {printf "%d", s / 1024}'; }
g_song() {
  local a b c d m
  tst C38
  chk "the page is not served" sserve
  cat >$O/www/player.html <<'HTML'
<meta charset=utf-8><title>player</title><style>body{margin:0;height:100vh;background:#111;color:#eee;font:14px system-ui}ytmusic-player-bar{position:fixed;left:0;right:0;bottom:0;height:72px;display:block;background:#222}img{position:absolute;left:200px;top:16px;width:40px;height:40px}.title{position:absolute;left:256px;top:14px}.byline{position:absolute;left:256px;top:38px}</style>
<div id=l></div><ytmusic-player-bar><img class="image style-scope ytmusic-player-bar" alt="" src="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'><rect width='40' height='40' fill='red'/></svg>"><div class="title style-scope ytmusic-player-bar">Test Song</div><span class="byline style-scope ytmusic-player-bar"><a href="#">Test Band</a> • <a href="#">Test Album</a> • 2024</span><input type=range aria-label=Seek min=0 max=200 value=50 aria-valuetext="0 Minutes 50 Seconds of 3 Minutes 20 Seconds" style="position:absolute;left:0;top:-8px;width:100%;margin:0"><input type=range aria-label=Volume min=0 max=100 value=80 style="position:absolute;right:20px;top:24px;width:90px"></ytmusic-player-bar>
<script>l.innerHTML='<p>row</p>'.repeat(400);let n=0;setInterval(()=>{for(const p of l.children)p.textContent='row '+n;n++},100)</script>
HTML
  url http://127.0.0.1:8974/player.html 3
  s0
  goin
  sleep 4
  m=$(chromemem)
  a=$(chromecpu)
  sleep 8
  b=$(chromecpu)
  mk
  req "do=readsong" 0
  chk "the page was not read" waitfor "readsong: " 5
  sleep 3
  c=$(chromecpu)
  sleep 8
  d=$(chromecpu)
  print "INFO C38 $(since | grep -oE 'readsong: .*'); all of Chrome, 400 rows changed 10 times a second: $(calc "($b - $a) / 8 * 100")% of a core before, $(calc "($d - $c) / 8 * 100")% after; $m MB before, $(chromemem) MB after" >>$O/results.txt
  chk "the song: $(since | grep -oE 'readsong: .*')" has "readsong: title=Test Song by=Test Band cover=[0-9]"
  chk "the place in the song: $(since | grep -oE 'part=[^ ]*')" has "part=0.25"
  shot c38
  ok
  kill $SS 2>/dev/null
  wait $SS 2>/dev/null
}
# A screenshot dragged over a window in focus must not be captured by the tile, so you can drop it in another
# desktop or app. C26: over a window without a rest it stays on your screen; C27: after a rest it is in the page and
# comes out at the edge; dropped in the page it is the page's.
g_dragout() {
  local DP DRAGBOX=$O/dragsource
  swiftc -O -suppress-warnings -o $DRAGBOX $W/tests/screen/drag-source.swift
  url 'data:text/html,<title>wait</title><body%20style="margin:0;height:100vh;background:%23cde"%20ondragover="event.preventDefault()"%20ondrop="event.preventDefault();document.title=`got%20`+event.dataTransfer.getData(`text`)">' 3
  s0
  "$DRAGBOX" $((SW * 0.85)) $((SH * 0.8)) >$O/dragsource.txt 2>&1 &
  DP=$!
  sleep 1.5
  tst C26
  s0
  req "do=leave" 0.3
  mk
  MW=2.5 mouse drag view 0.85 0.8 0.5 0.4 0.3 0.5
  probe
  chk "it went into the window" hasnt "drop: "
  chk "the drag did not start: $(<$O/dragsource.txt)" eval "grep -q ended $O/dragsource.txt"
  ok
  tst C27
  req "do=leave" 0.3
  mk
  MW=4 mouse drag view 0.85 0.8 0.5 0.4 0.5 0.4 0.5 0.4 0.75 0.5 0.995 0.5
  probe
  chk "a rest over the window did not go in" has "drop: a drag from another app"
  chk "it did not come out at the edge" has "out: window $TW why=(drag|edge)"
  chk "the page took it: $(ptitle)" same "$(ptitle)" wait
  req "do=leave" 0.3
  mk
  MW=3.5 mouse drag view 0.85 0.8 0.5 0.4 0.5 0.4 0.5 0.4 0.4 0.5
  chk "a drop in the page was lost" titled 'got from another app' 4
  since | grep -E "drop:|out:|in:|do: mouse" >$O/dragout.txt
  ok
  kill $DP 2>/dev/null
}
# C28: a window you made small has the corner of every other one when it fills the view, not 3 times it. C29:
# Command-K on the canvas finds a window
g_corner() {
  local w
  tst C28
  w=$TW
  s0
  wr "do=scale 0.3" "do: scale window" 3 0.6
  probe
  req "do=go $(pv num)" 1.5
  probe
  chk "near full its corner is $(pv corner) points at zoom $(pv scale)" eval 'ge "$(pv scale)" 1.5 && ge "$(pv corner)" 5 && le "$(pv corner)" 10.5'
  shot c28
  req "do=menuitem focus" 1.5
  probe
  chk "in focus its corner is $(pv corner) points" le "$(pv corner)" 10.5
  shot c28b
  req "do=leave" 0.3
  wr "do=scale 1" "do: scale window" 3 0.6
  ok
  tst C29
  s0
  mouse click view all
  sleep 1
  mk
  press 40 cmd
  chk "Command-K on the canvas opened nothing" waitfor "switcher: open" 3
  req "do=switcher-close" 0.4
  ok
}
# These rows share one launch and one quit: each quit takes the hidden displays away, and the window server has
# stopped after one.
# Row C30. No display may end while the app runs.
g_live() {
  local a b c
  tst C30
  s0
  mk
  req "liveWindows=2" 1
  probe
  a=$(pv shared)
  chk "not 2 places at the start: $(pv places)" same "$(pv places)" 2
  mk
  req "liveWindows=4" 0
  chk "no 4 places in 20 s" waitfor "[|] 4 places of" 20
  sleep 4
  probe
  b=$(pv shared)
  chk "4 asked, $(pv places) places" same "$(pv places)" 4
  chk "no window more is live: shared $a, then $b" eval "(( $b < $a ))"
  chk "the canvas left the screen" hasnt "canvas away"
  chk "no new streams after the new displays" has "stage: new streams"
  shot c30
  since | grep -E 'stage: (one|[0-9]+x)|reconfig' | head -8
  mk
  req "liveWindows=2" 0
  chk "no 2 places in 3 s" waitfor "[|] 2 places of" 3
  sleep 3
  probe
  c=$(pv shared)
  chk "back to 2: shared $a, now $c" same "$c" "$a"
  chk "a display ended while the app runs" hasnt "hidden display removed"
  chk "the canvas left the screen on the way back" hasnt "canvas away"
  chk "the app is on no Space of its own" same "$(pv space)" true
  mk
  req "liveWindows=4" 0
  chk "the spare displays did not serve at once" waitfor "[|] 4 places of" 2
  chk "a new display was made for it" hasnt "hidden display more"
  sleep 2
  req "liveWindows=2" 2
  ok
}
#
# C45 the handle opens the stack, no card over another, the view stays, the backdrop is there; C46 it works as the
# canvas does; C47 sizes and view come back; C48 the handle leaves the page alone; C49 room beside a stack; C50 the
# keys; C51 an open stack at rest costs nothing
g_stacks() {
  local z at own n t c0 c1
  openmore 3
  J2=$(others | head -1)
  J3=$(others | sed -n 2p)
  sz 900x1000
  s0
  mouse click view all
  sleep 1
  probe
  own=$(pv owns)
  tst C45
  req "do=stack $JT $J2 $J3" 1.5
  zoom 30
  mouse move view empty
  sleep 0.5
  probe
  z=$(pv scale)
  at=$(pv offset)
  chk "no handle on the closed stack" ge "$(pv handle)" 30
  chk "the closed stack reaches $(pv stackbad) windows" same "$(pv stackbad)" 0
  shot c45
  mk
  mouse move view opener
  sleep 0.3
  probe
  chk "the handle does not say what it does: $(pv handle) wide" ge "$(pv handle)" 80
  shot c45h
  mouse click view opener
  chk "the handle did not open it" waitfor "stack: fanned out" 3
  sleep 1
  probe
  shot c45b
  chk "cards open: $(pv fan)" same "$(pv fan)" 3
  chk "$(pv stackbad) cards over each other or past the view" same "$(pv stackbad)" 0
  chk "the backdrop is at $(pv shade)" near "$(pv shade)" 1 0.01
  chk "the view moved" same "$(pv scale) $(pv offset)" "$z $at"
  ok
  tst C46
  mk
  mouse move view own1
  sleep 0.4
  probe
  chk "no ring under the pointer: $(pv halo)" diff_ "$(pv halo)" nil
  mouse click view own1
  sleep 1.2
  probe
  chk "a click did not go to the card" diff_ "$(pv scale)" "$z"
  chk "the stack closed: $(pv fan)" same "$(pv fan)" 3
  shot c46
  req "do=fingers tap4" 1.2
  probe
  chk "four fingers did not show the stack again: $(pv scale) $(pv offset)" same "$(pv scale) $(pv offset)" "$z $at"
  chk "they closed it: $(pv fan)" same "$(pv fan)" 3
  chk "it gathered by itself" hasnt "stack: gathered"
  shot c46b
  ok
  tst C47
  mk
  mouse click view empty
  chk "a press outside did not close it" waitfor "stack: gathered" 3
  sleep 1
  probe
  chk "sizes were $own, now $(pv owns)" same "$(pv owns)" "$own"
  chk "the view moved" same "$(pv scale) $(pv offset)" "$z $at"
  chk "the backdrop stays: $(pv shade)" near "$(pv shade)" 0 0.01
  chk "open: $(pv fan)" same "$(pv fan)" 0
  shot c47
  ok
  tst C48
  mk
  req "do=stack $J2 $J3 $JT" 0.3
  req "do=unstack $JT" 1
  req "do=stack $JT $J2 $J3" 1.5
  zoom 30
  mouse move view middle
  sleep 0.5
  probe
  chk "the handle is over the page you point at: $(pv handle)" same "$(pv handle)" 0
  mouse move view empty
  sleep 0.5
  probe
  chk "it did not come back" ge "$(pv handle)" 30
  goin
  probe
  chk "it is over the page you work in" same "$(pv handle)" 0
  s0
  ok
  tst C49
  for n in grid around; do
    wr "do=arrange $n" "do: arrange $n, " 4 1.2
    mouse click view all
    sleep 1
    probe
    chk "$n: the stack reaches $(pv stackbad) windows" same "$(pv stackbad)" 0
    shot c49-$n
    wr "do=undo" "do: undo, " 3 1
  done
  wr "do=arrange fill" "do: arrange fill, " 4 1.5
  probe
  chk "Fill Screen: the stack reaches $(pv stackbad) windows" same "$(pv stackbad)" 0
  shot c49-fill
  wr "do=undo" "do: undo, " 3 1
  ok
  tst C50
  mouse click view all
  sleep 1
  mk
  press 1 ctrl opt
  chk "the key did not open it" waitfor "stack: fanned out" 3
  sleep 1
  n=$(pv test)
  press 124
  press 36
  chk "Return did not take the next card" waitfor "stack: gathered .* on top" 3
  sleep 1
  ok
  tst C51
  req "do=leave" 0.3
  mouse click view all
  sleep 1
  mk
  press 1 ctrl opt
  waitfor "stack: fanned out" 3
  sleep 3
  t=$(pgrep -x Chukki)
  c0=$(ps -o cputime= -p $t | awk -F: '{print $1*60+$2}')
  sleep 5
  c1=$(ps -o cputime= -p $t | awk -F: '{print $1*60+$2}')
  print "INFO C51 open stack at rest: $(calc "($c1 - $c0) / 5 * 100")% of a core" >>$O/results.txt
  mouse click view empty
  waitfor "stack: gathered" 3
  req "do=unstack $JT" 1
  s0
  ok
}
# On pages of my own. C43: the next key changes title, artist and cover; a drag on the line moves the song. C44: two
# players, the key of one leaves the other alone
g_players() {
  local w a b
  tst C43
  chk "the page is not served" sserve
  cat >$O/www/two.html <<'HTML'
<meta charset=utf-8><title>player</title><style>body{margin:0;height:100vh;background:#111;color:#eee;font:14px system-ui}ytmusic-player-bar{position:fixed;left:0;right:0;bottom:0;height:72px;display:block;background:#222}img{position:absolute;left:200px;top:16px;width:40px;height:40px}.title{position:absolute;left:256px;top:14px}.byline{position:absolute;left:256px;top:38px}button{position:absolute;top:20px}</style>
<ytmusic-player-bar><img id=i class="image style-scope ytmusic-player-bar" alt=""><div id=s class="title style-scope ytmusic-player-bar"></div><span class="byline style-scope ytmusic-player-bar"><a id=y href="#"></a></span><button id=p aria-label=Play style="left:60px">p</button><button id=x aria-label=Next style="left:120px">n</button><input id=k type=range aria-label=Seek min=0 max=200 value=50 style="position:absolute;left:0;top:-8px;width:100%;margin:0"></ytmusic-player-bar>
<script>
const r=8000,n=r*200,d=new DataView(new ArrayBuffer(44+n*2)),t=(o,x)=>[...x].forEach((c,j)=>d.setUint8(o+j,c.charCodeAt(0))),u=(o,v)=>d.setUint32(o,v,true);
t(0,'RIFF');u(4,36+n*2);t(8,'WAVEfmt ');u(16,16);u(20,65537);u(24,r);u(28,r*2);u(32,1048578);t(36,'data');u(40,n*2);for(let j=0;j<n;j++)d.setInt16(44+j*2,130*Math.sin(j*.345),true);
const a=new Audio(URL.createObjectURL(new Blob([d],{type:'audio/wav'}))),name=location.search.slice(1)||'A';let at=0;a.loop=true;
const show=()=>{const c=['red','lime','blue'][at%3];s.textContent=name+' Song '+(at+1);y.textContent=name+' Band '+(at+1);i.src="data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'><rect width='40' height='40' fill='"+c+"'/></svg>"};show();
a.onplay=()=>{document.title='song on';p.ariaLabel='Pause'};a.onpause=()=>{document.title='song off';p.ariaLabel='Play'};
p.onclick=e=>{e.stopPropagation();a.paused?a.play():a.pause()};x.onclick=e=>{e.stopPropagation();at++;show()};k.onclick=e=>e.stopPropagation();k.oninput=()=>a.currentTime=+k.value;setInterval(()=>{if(!a.paused)k.value=a.currentTime},500);onclick=()=>a.paused&&a.play()</script>
HTML
  s0
  goin
  url "http://127.0.0.1:8974/two.html?A" 4
  w=$TW
  req "do=webapp" 0.3
  s0
  goin
  mk
  mouse click tile 0.5 0.3
  want 'song on*' "the click did not reach the page"
  chk "no sound seen" waitfor "media: window $w audio" 14
  req "do=leave" 0.3
  mouse click view all
  sleep 3
  probe
  chk "the song is $(pv playname)" same "$(pv playname)" A_Song_1
  chk "its cover is of $(pv artof)" same "$(pv artof)" A_Song_1
  shot c43
  mouse move view playcover
  sleep 1
  mouse click view playnext
  sleep 3
  probe
  chk "after next: $(pv playname) by $(pv playby)" same "$(pv playname)/$(pv playby)" "A_Song_2/A_Band_2"
  chk "after next its cover is of $(pv artof)" same "$(pv artof)" A_Song_2
  shot c43b
  mk
  mouse move view playcover
  sleep 0.8
  mouse drag view songat20 songat70
  chk "the drag did not move the song: $(since | grep -oE 'play: window.*' | tail -1)" waitfor "play: window $w is at (69|70|71)% of the song" 4
  sleep 1.5
  probe
  chk "the line is at $(pv songat)" near "$(pv songat)" 0.71 0.03
  shot c43c
  ok
  tst C44
  openmore 1
  url "http://127.0.0.1:8974/two.html?B" 4
  b=$TW
  req "do=webapp" 0.3
  s0
  goin
  mk
  mouse click tile 0.5 0.3
  want 'song on*' "the click did not reach the second page"
  chk "no second sound" waitfor "media: window $b audio" 14
  req "do=leave" 0.3
  mouse click view all
  sleep 3
  mouse move view playcover
  sleep 1
  probe
  chk "rows for the others: $(pv rows)" ge "$(pv rows)" 1
  chk "the bar shows $(pv playtile), the row $(pv rowname)" diff_ "$(pv playname)" "$(pv rowname)"
  shot c44
  a=$(pv rowname)
  n=$(pv playname)
  mk
  mouse click view rowkey
  sleep 2.5
  probe
  chk "the row's key stopped the other one too: $(pv playname) on=$(pv playon)" same "$(pv playname)/$(pv playon)" "$n/true"
  chk "the row's song plays on" same "$(pv rowname)/$(pv rowon)" "$a/false"
  shot c44b
  mk
  mouse click view playkey
  sleep 3
  probe
  chk "stopping one started the other: $(pv playon) $(pv rowon)" same "$(pv playon)/$(pv rowon)" "false/false"
  chk "a key went to a window it is not of" hasnt "media: window [0-9]+ audio"
  shot c44c
  ok
  kill $SS 2>/dev/null
  wait $SS 2>/dev/null
}
stack_key_rows() {
  tst K16
  s0
  mk
  req "do=stack $J2 $J3 $JT" 1.5
  req "do=fan $JT" 1
  press 124
  press 36
  waitfor "stack: gathered" 4
  chk "no gathered row" has "stack: gathered"
  ok
  tst S13
  s0
  mk
  req "do=fan $JT" 1
  req "do=gather" 1
  req "do=unstack $JT" 1
  wr "do=undo" "do: undo, " 3 0.3
  req "do=stack $J2 $JT" 1.5
  MW=1 mouse drag view top 0.9 0.15 opt
  waitfor "stack: window [0-9]+ torn off its pile" 3
  sleep 0.5 # B1: do=tearoff is gone, a real Option-drag of the pile top card
  chk "no fan row" has "stack: fanned out"
  chk "no gathered row" has "stack: gathered"
  chk "no unstacked row" has "stack: unstacked"
  chk "no undo row" has "do: undo, "
  chk "no torn off row" has "torn off its pile"
  ok
  tst S15
  s0
  req "do=stack $J2 $JT" 1.5
  mk
  req "do=peek $JT" 2.5
  chk "no peek row" has "do: peek, pile of window"
  ok
  tst S14
  s0
  mk
  mouse click view badge
  waitfor "stack: fanned out" 3
  sleep 0.4
  chk "no fanned row" has "stack: fanned out"
  mouse click view empty
  waitfor "stack: gathered" 3
  chk "no gathered row" has "stack: gathered"
  ok
  tst M10
  s0
  req "do=unstack $JT" 1
  mk
  req "do=menu $JT" 1
  chk "menu lines missing" has "Rename.*Window Size.*Colour.*Close Window"
  press 53
  ok
}

stack_pick_rows() {
  tst E20
  s0
  mouse click view all
  sleep 0.8
  mk
  mouse click view own1 cmd
  mouse click view own2 cmd
  mouse click view stackpicks
  sleep 0.8
  chk "no stack from the bar" has "stack: \[[0-9]+\] on window [0-9]+"
  wr "do=undo" "do: undo, " 3 0.8
  mk
  mouse click view own1 cmd
  mouse click view own2 cmd
  probe
  if [[ $(pv picks) == 2 ]]; then
    mouse click view closepicks
    sleep 3
  fi
  chk "2 windows were not closed: $(cnt "closed: window")" same "$(cnt "closed: window [0-9]+")" 2
  chk "the test window was closed" hasnt "closed: window $TW"
  probe
  chk "still selected: picks=$(pv picks)" same "$(pv picks)" 0
  mk
  mouse click view own1 cmd
  probe
  [[ $(pv picks) == 1 ]] && {
    press 51 cmd
    sleep 2.5
  }
  chk "Command-Delete did not close it" has "closed: window [0-9]+"
  chk "the test window was closed" hasnt "closed: window $TW"
  ok
}

# The stack rows that g_p1keys and g_p0picks run too, here in the launch of g_stacks.
g_oldstacks() {
  sz 0
  stack_key_rows
  stack_pick_rows
}
# The shortcuts no other row presses, as real keys through the window server, in one launch. Close and Share are
# left out: the first could meet a window of yours, the second opens a menu that stops the test.
g_realkeys() {
  local c J2 T2 k codes=(0 18 19 20 21 23 22 26 28 25)
  openmore 1
  J2=$(others | head -1)
  s0
  mouse click view all
  sleep 1
  mouse move view empty
  probe
  tst H01
  for c in 35:profile 17:recent 3:fill; do
    mk
    press ${c%%:*} ctrl opt
    chk "the key for ${c#*:} arranged nothing" waitfor "arrange: " 4
    sleep 1.2
    req "do=undo" 1.2
  done
  ok
  tst H02
  mk
  press 37 ctrl opt
  chk "L did not lock" waitfor "lock: Pan and Zoom, Window Positions" 3
  sleep 0.4
  shot h02
  press 5 ctrl opt
  chk "it arranged while locked" has "lock: Arrange and Stack held"
  sleep 0.5
  shot h02b
  mk
  press 37 ctrl opt
  chk "L did not unlock" waitfor "lock: nothing" 3
  ok
  tst H03
  mk
  press 40 ctrl opt
  chk "K opened nothing" waitfor "switcher: open" 3
  sleep 0.4
  shot h03
  press 53
  chk "Escape left it open" waitfor "switcher: closed with Escape" 3
  mk
  press 44 ctrl opt
  chk "/ opened nothing" waitfor "modal: sheet open" 3
  sleep 0.5
  shot h03b
  press 53
  chk "Escape left the sheet" waitfor "modal: closed with Escape" 3
  ok
  tst H04
  if ((JT > 9 || J2 > 9)); then WHY="not tested: the test windows are numbers $JT and $J2, the keys go to 9"; else
    mk
    press $codes[$((JT + 1))] ctrl opt
    chk "the number $JT went nowhere" waitfor "jump: to window $TW by key" 3
    sleep 1.2
    mk
    press $codes[$((J2 + 1))] ctrl opt
    chk "the number $J2 went nowhere" waitfor "jump: to window [0-9]+ by key" 3
    sleep 1.2
    mk
    press 50 ctrl opt
    sleep 1.2
    probe
    chk "the last window: no flight" has "flight: "
    mk
    press 33 ctrl opt
    chk "[ did not go back" waitfor "history: back to window" 3
    sleep 1.2
    mk
    press 30 ctrl opt
    chk "] did not go forward" waitfor "history: forward to window" 3
    sleep 1
  fi
  ok
  tst H05
  s0
  goin
  mk
  press 45 ctrl opt
  chk "N opened no name field" waitfor "rename: window $TW, field open" 3
  sleep 0.4
  shot h05
  press 53
  chk "Escape left the field" waitfor "rename: window $TW, field closed" 3
  ok
  tst H06
  req "do=leave" 0.3
  req "do=stack $JT $J2" 1.5
  s0
  mk
  press 32 ctrl opt
  chk "U did not take the stack apart" waitfor "stack: unstacked" 3
  sleep 1
  ok
  tst H07
  s0
  mouse move view empty
  for c in 12 0.02; do
    mk
    req "do=pinch $c" 0
    chk "no pinch $c" waitfor "do: pinch done" 3
    sleep 1.2
    probe
    chk "after pinch $c the zoom stays past its limit: $(pv scale)" eval 'ge "$(pv scale)" 0.0599 && le "$(pv scale)" 1.001'
    print "INFO H07 pinch $c ends at zoom $(pv scale)" >>$O/results.txt
  done
  ok
  tst H08
  s0
  mk
  url $YT 6
  goin
  if waitfor "mini: window $TW plays a video" 20; then
    mk
    press 16 ctrl opt
    chk "Y did not stop the video in its own window" waitfor "play: pause asked of window $TW" 3
    chk "it plays on" waitfor "media: window $TW quiet" 8
    sleep 3
    mk
    press 16 ctrl opt
    chk "Y did not play it again after the pause" waitfor "play: play asked of window $TW" 3
    chk "it stands" waitfor "media: window $TW audio" 8
  else WHY="not tested: no video played"; fi
  ok
} # no click: the page plays by itself, and a click stops it
g_newrows() {
  local g
  for g in ${=ROWS:-corner playbar dragout pips moveout saver sharp dismiss closeall live}; do g_$g; done
} # ROWS="corner playbar": only these
g_apart() {
  tst C14
  chk "the page is not served" sserve
  print '<title>apart</title><body style="background:#573">this closes itself<script>setTimeout(()=>close(),9000)</script>' >$O/www/t.html
  mk
  open -na "Google Chrome" --args --incognito --app="http://127.0.0.1:8974/t.html"
  chk "a web app's window got no tile" waitfor 'new: window [0-9]+ from Chrome' 8
  sleep 1.5
  shot c14
  chk "it did not close" waitfor 'closed: window [0-9]+' 14
  ok
  kill $SS 2>/dev/null
  tst C15
  s0
  goin
  mk
  req "do=click 0.836 0.022" 1.2
  shot c15
  chk "Chrome's extensions list is not in the picture" has "part of the stage, over it"
  press 53
  sleep 0.6
  ok
  tst C16
  url "https://www.google.com/maps/@12.9716,77.5946,14z" 6
  s0
  goin
  want '*Maps*' "no map: $(ptitle)"
  shot c16a
  mk
  req "do=meter on" 0
  MW=2.5 mouse drag tile 0.7 0.6 0.5 0.4 0.7 0.6 0.5 0.4
  req "do=scroll 0 -2 2" 2.5
  req "do=meter off" 0.5
  bm "Google Maps, a drag then a zoom" "$(since | grep -oE 'canvas: .screen frames: [0-9]+ new, [0-9]+ idle, [0-9]+ not sent; longest stretch without a new picture [0-9]+' | sed 's/canvas: .screen frames: //' | tr '\n' '|') cpu $(since | grep -oE 'cpu=[0-9]+' | cut -d= -f2 | tr '\n' ' ')"
  shot c16
  ok
}
# Command-number between two live windows, each on a hidden display of its own: the pointer is in the window at
# every landing and never thrown out at an edge
g_jumps() {
  local j i n w
  tst N10
  openmore 1
  j=$(others | head -1)
  goin
  for i in {1..10}; do for n in $j $JT; do
    mk
    req "do=go $n" 0.8
    w=$(since | grep -oE 'do: go [0-9]+, window [0-9]+' | tail -1 | grep -oE '[0-9]+$')
    probe
    chk "jump $i to window $w: the pointer is in $(pv inside)" same "$(pv inside)" "$w"
    chk "jump $i: out at the edge" hasnt "why=edge"
  done; done
  ok
}
g_pagequit2() { pagequit N07 2; }
# The quit request macOS sends at a restart or a logout, sent by another process as macOS does: the answer is
# "later", never "cancel", which stops the restart.
g_pagequit3() {
  tst N08
  vplayer
  mk
  press 3
  pagein
  mk
  swift -e 'import AppKit; NSRunningApplication.runningApplications(withBundleIdentifier: "app.chukki.mac").first?.terminate()'
  quitwait "quit: (out of full screen|full screen exit timed out|given up)"
  q_sigterm N08 "a quit request from"
  chk "the quit did not wait for the page" has "quit: waits for a page's full screen"
  chk "no row that every page is out" has "full screen: every page is out"
  chk "asked a second time: the first answer was cancel" same "$(cnt 'quit: asked by')" 1
  chk "Chukki still runs" same "$(pgrep -x Chukki | wc -l | tr -d ' ')" 0
  /bin/cp -f $LOG $O/N08.log
  quitted $TW
  kill $VS 2>/dev/null
  NOTW=1
  start --hooks
  ok
}
# Group sites: what pages ask of Chrome, on one page served on this Mac. No row goes into full screen. No permission
# is given: the location question is closed with Escape.
# Protected video: group drm. A web app's window, Chrome's extensions list and Maps: group apart. A tab dragged out:
# group tabout.
sserve() {
  mkdir -p $O/www
  print 'a test file of Chukki' >$O/www/d.txt
  cat >$O/www/s.html <<'HTML'
<title>ready</title><style>body{margin:0;overflow:hidden}canvas{position:fixed;inset:0;width:100%;height:100%}div{position:fixed;left:0;right:0;bottom:0;height:50%;display:grid;grid-template-columns:repeat(5,1fr)}div>*{opacity:.8;font-size:24px}</style>
<canvas id=c></canvas><input type=file id=f hidden><div><button id=b1>file</button><button id=b2>alert</button><button id=b3>where</button><button id=b4>download</button><button id=b5>pop-up</button></div>
<script>
const say=t=>document.title=t,g=c.getContext('webgl');let n=0,keys=0,prints=0,was=0;const late=[];
(function draw(){const t=performance.now();if(was&&t-was>12.5)late.push((t/1000|0)+'s+'+Math.round(t-was));was=t;n++;const k=n%120/120;g.clearColor(k,1-k,.5,1);g.clear(g.COLOR_BUFFER_BIT);requestAnimationFrame(draw)})();
onkeydown=e=>{if(e.key=='a')say('keys '+ ++keys);if(e.key=='l'){const c={};for(const x of late)c[x.split('s')[0]]=(c[x.split('s')[0]]||0)+1;say('late '+late.length+' by second '+JSON.stringify(c).replace(/["{}]/g,''))}};onresize=()=>{if(performance.now()>2500)say('size '+innerWidth+'x'+innerHeight)};onafterprint=()=>say('prints '+ ++prints);
b1.onclick=()=>{say('file asked');f.click()};f.oncancel=()=>say('file cancelled');
b2.onclick=()=>{alert('Chukki test');say('alert closed')};
b3.onclick=()=>{say('where asked');navigator.geolocation.getCurrentPosition(()=>say('where given'),e=>say('where refused '+e.code))};
b4.onclick=()=>{const a=document.createElement('a');a.href='d.txt';a.download=new URLSearchParams(location.search).get('d');a.click();say('download asked')};
b5.onclick=()=>{const w=open('about:blank','t','width=600,height=400');say(w?'pop-up open':'pop-up blocked');setTimeout(()=>{w&&w.close();say('pop-up closed')},4000)};
</script>
HTML
  python3 -m http.server 8974 --bind 127.0.0.1 --directory $O/www >$O/sserve.log 2>&1 &
  SS=$!
  local i
  for i in {1..50}; do
    curl -sf -o /dev/null http://127.0.0.1:8974/s.html && return 0
    sleep 0.1
  done; return 1
}
titled() {
  local i
  for i in {1..$((${2:-5} * 3))}; do
    probe
    [[ "$(ptitle)" == ${~1} ]] && return 0
    sleep 0.2
  done; return 1
}                                                            # the page's title becomes $1, a pattern
want() { titled "$1" ${3:-5} || chk "$2: $(ptitle)" false; } # the title in the reason is the one at the end of the wait
g_sites() {
  local dl=chukki-test-$$.txt low w
  tst C01
  chk "the page is not served" sserve
  url "http://127.0.0.1:8974/s.html?d=$dl" 3
  s0
  goin
  want ready "the page did not load"
  sleep 1
  vmeter 6 "WebGL page that draws every frame"
  low=$(since | grep -oE 'canvas: \[screen frames: [0-9]+ new' | grep -oE '[0-9]+' | sed '1d;$d' | sort -n | head -1)
  chk "a second with only ${low:-no} new pictures on the glass, of 120" eval "(( ${low:-0} >= 118 ))"
  ok # the first and last second are cut by the meter's start and stop
  press 37
  titled 'late *' 3
  bm "the page's own late frames (over 12.5 ms) since its load" "$(ptitle)"
  tst C02
  press 3 cmd
  sleep 0.5
  press 0
  shot c02
  probe
  chk "a letter for the find bar went to the page: $(ptitle)" eval "[[ '$(ptitle)' != keys* ]]"
  press 53
  press 0
  want 'keys 1' "after the find bar closed the page got no key"
  ok
  tst C03
  mouse click tile 0.13 0.75
  want 'file asked' "the press did not reach the page"
  sleep 1
  shot c03
  press 53
  want 'file cancelled' "Escape did not close the file picker"
  ok
  tst C04
  mouse click tile 0.32 0.75
  sleep 0.7
  shot c04
  press 53
  want 'alert closed' "Escape did not close the page's alert"
  ok
  tst C05
  mouse click tile 0.52 0.75
  want 'where asked*' "the press did not reach the page"
  sleep 0.7
  shot c05
  press 53
  chk "the location question got no Escape" hasnt "press 53 refused"
  sleep 0.7
  probe
  chk "a permission was given: $(ptitle)" eval "[[ '$(ptitle)' != 'where given'* ]]"
  shot c05b
  ok
  tst C06
  mouse click tile 0.71 0.75
  want 'download asked*' "the press did not reach the page"
  sleep 1
  shot c06
  chk "Chrome did not fetch the file" grep -q 'GET /d.txt' $O/sserve.log
  has 'part of the stage, over it: ..Google Chrome' && press 53
  sleep 0.5
  [[ -f ~/Downloads/$dl ]] && /bin/rm -f ~/Downloads/$dl
  ok # only the file this row made, by its own name
  # C07: while the pop-up is open it is the newest window, so the probe reads it and not the page: the app's own
  # rows say that it got a tile and closed
  tst C07
  mouse click tile 0.90 0.75
  chk "the pop-up got no tile" waitfor 'new: window [0-9]+ from Chrome "about:blank" -> place' 5
  shot c07
  chk "the pop-up did not close" waitfor 'closed: window [0-9]+ "about:blank"' 8
  want 'pop-up closed*' "the page did not go on after its pop-up"
  bm "pop-up window, its frames: $(since | grep -oE 'flight: .*' | head -2 | tr '\n' ';')" "slowest drawing step $(since | grep -oE 'slow: commit [0-9.]+' | grep -oE '[0-9.]+$' | sort -n | tail -1) ms"
  ok
  tst C08
  goin
  press 34 cmd opt
  want 'size *' "the developer tools did not open beside the page" 6
  w=$(ptitle)
  shot c08
  press 34 cmd opt
  sleep 1
  probe
  chk "the developer tools did not close: $(ptitle)" eval "[[ '$(ptitle)' == 'size '* && '$(ptitle)' != '$w' ]]"
  press 35 cmd
  sleep 2
  shot c08p
  press 53
  want 'prints 1*' "Escape did not close the print page" 6
  ok
  press 37
  titled 'late *' 3
  print "BENCH C08 the page's own late frames through all of it: $(ptitle)" | tee -a $RES
  kill $SS 2>/dev/null
}
# 240 points of hand are 240 on the glass, in a window drawn at 46% and on the canvas
f34() {
  local a b e
  tst F34
  s0
  zoom 46
  clickin 0.3 0.5
  probe
  for e in "6 0" "0 -5" "-6 0"; do
    probe
    a=$(pv seen)
    mk
    req "do=hand $e 40 past" 1
    probe
    b=$(pv seen)
    chk "hand $e x 40 moved the pointer from $a to $b" near "$(awk -v a=$a -v b=$b 'BEGIN{split(a,p,",");split(b,q,",");print sqrt((p[1]-q[1])^2+(p[2]-q[2])^2)}')" "$(awk -v e="$e" 'BEGIN{split(e,p," ");print 40*sqrt(p[1]^2+p[2]^2)}')" 8
    say "INFO F34 hand $e: $(since | grep -oE 'worst step else.*ends' | tail -1) land(n,median,max ms)=$(pv land)"
    chk "the pointer stood still" has "longest (0|8|16) ms"
  done
  chk "macOS took no added moves" hasnt "macOS takes no added moves"
  ok
}
# hover on a tile that is not active, then a four-finger tap: it goes almost full screen, highlighted, with the
# near-full mark in the title
f35() {
  local o
  tst F35
  openmore 1
  o=$(others | head -1)
  s0
  req "do=fingers tap4" 1.2
  mouse move view own1
  probe
  chk "no ring on the window under the pointer: $(pv halo)" diff_ "$(pv halo)" nil
  shot f35
  mk
  req "do=fingers tap4" 1.2
  chk "the tap did not go to the window under the pointer" has "go: to window [0-9]+, under the pointer"
  probe
  chk "zoom $(pv scale) after the tap" ge "$(pv scale)" 0.8
  req "do=fingers tap4" 1.2
  probe
  chk "the next tap did not go back to all: $(pv scale)" le "$(pv scale)" 0.75
  zoom 46
  mouse move view near
  shot f35b
  mk
  mouse click view near
  sleep 1
  probe
  chk "the near full mark: zoom $(pv scale)" ge "$(pv scale)" 0.8
  chk "it went into focus mode" hasnt "focus mode: in"
  ok
}
# Even when an app with no tile has the front, the hover and the four-finger tap must act and leave a row. The title
# click then gives the window the keyboard, whoever had the front.
f36() {
  local p
  tst F36
  swiftc -O -suppress-warnings -o $O/front $W/tests/screen/front-app.swift || {
    WHY="F36 not tested: front-app.swift did not compile"
    ok; return
  }
  s0
  zoom 100
  mouse move view middle
  mk
  $O/front &
  p=$!
  waitfor "front: front" 5
  chk "the other app did not take the front" has "front: front"
  req "do=fingers tap4" 1.2
  probe
  chk "the tap did nothing: zoom $(pv scale)" le "$(pv scale)" 0.75
  mk
  MW=0.05 mouse click view title
  waitfor "focus: window $TW|front: Google Chrome" 3
  sleep 0.5
  chk "Chrome did not get the front after the jump" has "front: Google Chrome"
  chk "the toast for lost keys" hasnt "did not take the keyboard"
  kill $p 2>/dev/null
  wait $p 2>/dev/null
  ok
}
# a tile can be small like the left one and expand nicely on hover
t12() {
  local s
  tst T12
  s0
  req "do=fingers tap4" 1.2
  mouse move view empty
  sleep 0.8
  probe
  chk "the map is open with no pointer on it: $(pv mapopen)" same "$(pv mapopen)" 0.000
  shot t12a
  mouse move view readout
  sleep 0.5
  probe
  chk "it did not open: $(pv mapopen)" same "$(pv mapopen)" 1.000
  shot t12b
  mk
  mouse click view readout
  chk "the zoom moved away from the pointer" has "map: the zoom readout, fit all"
  sleep 0.6
  mouse move view mapblock
  sleep 0.3
  probe
  chk "its block names window $(pv mapname)" same "$(pv mapname)" $TW
  shot t12c
  mouse move view empty
  sleep 1
  probe
  chk "it stayed open: $(pv mapopen)" same "$(pv mapopen)" 0.000
  film T12 "0 mapOpen=true" "90 mapOpen=false" "350 mapOpen=true" "1000 mapOpen=false" "1600 do=probe"
  chk "a part of the map is $(pv mapoff) points behind its glass" le "$(pv mapoff)" 0.5
  req "open=settings canvas" 1.5
  shot t12d
  press 13 cmd
  sleep 0.6
  ok
}
# Magic Fit, a four-finger tap into a window, another one out: only a manual zoom changes the zoom (100%, then 60%).
f39() {
  local z at
  tst F39
  s0
  wr "do=arrange fill" "do: arrange fill, " 4 1.5
  mouse move view own1
  probe
  z=$(pv scale) at=$(pv offset)
  shot f39a
  mk
  req "do=fingers tap4" 1.2
  chk "the tap did not go into the window" has "go: to window [0-9]+, under the pointer"
  req "do=fingers tap4" 1.2
  probe
  chk "all windows at $(pv scale) $(pv offset), it was $z $at after Magic Fit" same "$(pv scale) $(pv offset)" "$z $at"
  shot f39b
  wr "do=undo" "do: undo, " 3 1
  ok
}
g_feel() {
  url $EP 4
  f34
  f35
  f39
  f36
  t12
}
g_samezoom() {
  url $EP 4
  f35
  f39
}
# Every action has a key. F37: Control-Option-O moves the window with the keyboard out, as its menu item does;
# Window > Bring Back brings it home.
g_hotkeys() {
  tst F37
  s0
  goin
  mk
  press 31 ctrl opt
  chk "Control-Option-O did not move it out" waitfor "moved out: window $TW to" 8
  sleep 1
  mk
  req "do=menuitem bringBack" 0.5
  chk "it did not come back" waitfor "stage: window $TW is at place" 12
  sleep 1.5
  ok
}
u09() {
  local x
  tst U09
  s0
  req "do=leave" 0.2
  zoom 20
  mouse move view empty
  for x in Blueprint Dusk Ember Tide Dawn Topo Wave Halftone Desktop Void Paper Graphite; do
    mk
    req "theme=$x" 0
    waitfor "theme: $x" 4
    sleep 0.7
    chk "no theme row for $x" has "theme: $x"
    shot u09-$x
  done
  req "theme=$TH0" 1
  ok
}
g_themes() { u09; }
# F03 to F08: clicks land where you aim, and the window's edge is the way out and in
fclicks() {
  local w c0 z e
  tst F03
  s0
  zoom 70
  probe
  c0=$(page clicks)
  mouse click tile 0.3 0.4
  sleep 1.2
  probe
  w=${$(pv size)%x*}
  chk "no click=true at 70%" has "in: window $TW .* click=true"
  chk "no page click" diff_ "$(page clicks)" "$c0"
  chk "page click x $(page x) not 0.3 of $w" near "$(page x)" $(pagex 0.3) 2
  ok
  tst F04
  s0
  wr "do=scale 0.5" "do: scale window" 3 0.6
  zoom 100
  probe
  c0=$(page clicks)
  mouse click tile 0.25 0.25
  sleep 1.2
  probe
  w=${$(pv size)%x*}
  chk "no page click" diff_ "$(page clicks)" "$c0"
  chk "page click x $(page x) not 0.25 of $w" near "$(page x)" $(pagex 0.25) 2
  s0
  wr "do=scale 1" "do: scale window" 3 0.6
  ok
  tst F05
  for z in 2 3; do
    s0
    sz $z
    zoom 100
    probe
    c0=$(page clicks)
    mouse click tile 0.5 0.5
    sleep 1.2
    probe
    w=${$(pv size)%x*}
    chk "size $z: no page click" diff_ "$(page clicks)" "$c0"
    chk "size $z: page click x $(page x) not half of $w" near "$(page x)" $(pagex 0.5) 2
  done
  s0
  sz 0
  ok
  tst F06
  s0
  zoom 90
  clickin
  mk
  mouse move tile 1.008 0.5
  sleep 0.3
  probe
  chk "no out row within 50 ms of the move" within "do: mouse move tile 1.008" "out: window $TW" 50
  chk "inside is not nil" same "$(pv inside)" nil
  chk "away is not W" same "$(pv away)" $TW
  chk "pointer on the stage" same "$(pv onstage)" false
  shot f06
  ok
  tst F08
  probe
  c0=$(page clicks)
  mk
  mouse move tile 0.9 0.5
  sleep 0.3
  probe
  chk "no back in within 50 ms" within "do: mouse move tile 0.9" "back in: window $TW" 50
  chk "no in row with click=false" has "in: window $TW .* click=false"
  sleep 0.6
  probe
  chk "the page got a click" same "$(page clicks)" "$c0"
  ok
  tst F07
  s0
  zoom 70
  sz 3
  mk
  for e in "-0.008 0.5" "0.5 -0.008" "0.5 1.008"; do
    goin
    mouse move tile ${=e}
    sleep 0.4
    probe
    chk "pointer on the stage after $e" same "$(pv onstage)" false
  done
  chk "not 3 out rows" same "$(cnt "out: window $TW")" 3
  s0
  sz 0
  ok
}
g_edges() {
  url $EP 4
  f02
  fclicks
}
g_p0focus() { # e2e-page.html: the page counts clicks and keeps the last click's x in its title
  url $EP 4
  tst F01
  probe
  chk "the e2e page did not load, title $(ptitle)" same "$(page clicks)" 0
  # C7: the hardened runtime still loads MultitouchSupport (a launch row: the whole log)
  chk "touch watcher off" grep -qE "touch: watching [1-9]" $LOG
  s0
  mouse click tile 0.5 0.5
  sleep 1
  probe
  chk "no in row with click=true at 100%" has "in: window $TW .* zoom 100% click=true"
  chk "focus NOT taken" hasnt "focus: window $TW NOT focused"
  has "focus: window $TW focused" && chk "focus later than 200 ms" within "in: window $TW" "focus: window $TW focused" 200
  chk "no click sent" hasnt "no click sent"
  chk "probe inside is not W" same "$(pv inside)" $TW
  shot f01
  ok
  f02
  f33
  f38
  fclicks
  tst F09
  edgeout
  probe
  read x y w h <<<"$(vrect)"
  mk
  a=$(awk -v w=$w 'BEGIN{printf "%.4f", 1-1/w}')
  b=$(awk -v w=$w 'BEGIN{printf "%.4f", 1+3/w}')
  for i in {1..10}; do
    MW=0.12 mouse move tile $a 0.5
    MW=0.12 mouse move tile $b 0.5
  done
  sleep 0.5
  chk "a back in row in the 2 pt band" hasnt "back in:"
  chk "more than 1 out row" le "$(cnt "out: window")" 1
  ok
  tst F10
  edgeout
  mk
  mouse click view empty
  mouse move tile 0.9 0.5
  sleep 1
  probe
  chk "no click on empty canvas row" has "canvas: click 1 on empty canvas"
  chk "away is not nil" same "$(pv away)" nil
  chk "a back in row" hasnt "back in:"
  ok
  tst F11
  edgeout
  mk
  mouse right view empty
  sleep 0.5
  chk "no right-click menu row" has "menu: right-click on empty canvas"
  press 53
  mouse move tile 0.9 0.5
  sleep 1
  chk "a back in row" hasnt "back in:"
  ok
  for id in F12 F14; do # bug (2): W's bottom-left under the toolbar; F14 on Paper
    tst $id
    [[ $id == F14 ]] && wr "theme=Paper" "theme: Paper" 4
    s0
    zoom 100 bl
    clickin 0.6 0.3
    mk
    mouse move tile 0.05 1.008
    sleep 0.2
    probe
    chk "no out row" has "out: window $TW"
    chk "toolbar alpha $(pv toolbar) at 200 ms" near "$(pv toolbar)" 1 0.01
    shot ${(L)id}a
    mk
    mouse move view goto
    sleep 1
    probe
    chk "a back in row on the button" hasnt "back in:"
    chk "toolbar alpha $(pv toolbar) on the button" near "$(pv toolbar)" 1 0.01
    chk "inside not nil" same "$(pv inside)" nil
    mouse click view goto
    waitfor "modal: switcher open" 3
    chk "no switcher" has "modal: switcher open"
    shot ${(L)id}b
    req "do=switcher-close" 0.5
    [[ $id == F14 ]] && wr "theme=$TH0" "theme: $TH0" 4
    ok
  done
  tst F13
  s0
  zoom 100 br
  clickin 0.3 0.3
  mk
  mouse move tile 0.95 1.008
  sleep 0.2
  probe
  chk "no out row" has "out: window $TW"
  chk "map alpha $(pv map)" near "$(pv map)" 1 0.01
  shot f13
  mk
  mouse move view readout
  sleep 1
  probe
  chk "a back in row on the map" hasnt "back in:"
  chk "map alpha $(pv map) on the readout" near "$(pv map)" 1 0.01
  mouse click view readout
  waitfor "map: the zoom readout, fit all" 3
  chk "no readout row" has "map: the zoom readout, fit all"
  ok
  tst F15
  s0
  zoom 100 bl
  mk
  req "do=in" 0.1
  sleep 0.3
  probe
  chk "a shown bar covers the window you are in" same "$(pv barover)" false # B07: the page's corners stay clickable
  s0
  goin
  probe
  chk "in again: a shown bar covers the window" same "$(pv barover)" false
  ok
  tst F16
  s0
  zoom 100 bl
  clickin 0.6 0.3
  req "do=click 0.97 0.95 right" 0.8
  probe
  chk "no menu seen" ge "$(pv menus)" 1
  chk "a shown bar covers the window or its menu" same "$(pv barover)" false
  shot f16
  req "do=menukey 53" 0.8
  ok
  tst X01
  s0
  zoom 100 bl
  req "do=leave" 0.3
  mk
  mouse click view pad
  sleep 1
  probe
  chk "the click went in" hasnt "in: window"
  chk "the click went to the tile" hasnt "canvas: click 1 on tile $TW"
  chk "inside not nil" same "$(pv inside)" nil
  ok
  tst X03
  s0
  zoom 90
  clickin 0.5 0.5
  mk
  mouse move tile 0.05 1.008
  sleep 0.3
  chk "no out row" has "out: window $TW"
  mouse move view plus
  sleep 1
  probe
  chk "a back in row on plus" hasnt "back in:"
  chk "toolbar alpha $(pv toolbar)" near "$(pv toolbar)" 1 0.01
  mouse click view plus
  waitfor "menu: open" 3
  chk "no plus menu" has "menu: open"
  press 53
  ok
  tst X04
  s0
  zoom 100 bl
  clickin 0.6 0.3
  mk # as F12, the moves 120 ms apart (do=mouse posts to the same tap as sh: post)
  MW=0.12 mouse move tile 0.05 0.95
  MW=0.12 mouse move tile 0.05 1.008
  MW=0.12 mouse move view goto
  sleep 1
  chk "no out row" has "out: window $TW"
  chk "a back in row" hasnt "back in:"
  shot x04
  mouse click view goto
  waitfor "modal: switcher open" 3
  chk "no switcher" has "modal: switcher open"
  req "do=switcher-close" 0.5
  ok
  tst F26
  s0
  goin
  mk
  req "do=scroll 0 -6 3" 0.3
  req "do=fingers 3 2" 1
  probe
  chk "no stay row" has "do: fingers 3 moving 2: stay"
  chk "a touch row for 2 moving" hasnt "touch: "
  chk "inside not W" same "$(pv inside)" $TW
  sleep 2
  mk
  req "do=fingers 3 3" 0
  waitfor "touch: 3 fingers in window $TW" 4
  sleep 0.5
  chk "no touch row for 3 moving" has "touch: 3 fingers in window $TW"
  chk "no out row" has "out: window $TW"
  probe
  chk "the window is no longer yours after the touch" same "$(pv away)" $TW
  ok
  tst F31
  s0
  goin
  mk
  req "do=click 0.5 0.6" 2 # A1, C2: a page click guesses no menu, so no wide picture and no new stream
  chk "a page click went wide" hasnt "capture: window $TW part of the stage"
  chk "a page click made a stream" same "$(cnt "stream: window $TW")" 0
  ok
  tst F19
  s0
  goin
  mk
  activate com.apple.finder
  waitfor "out: window $TW why=other app" 3
  open -a $APP
  waitfor "resume: back in window $TW" 6
  probe
  chk "no resume row" has "resume: back in window $TW"
  chk "inside not W" same "$(pv inside)" $TW
  ok
  tst F20
  s0
  goin
  mk
  SCPRE=" $(pgrep -f screencapture | tr "\n" " ")"
  F20RAN=1
  press 21 cmd shift
  waitfor "screenshot: the system's screenshot started" 3
  chk "no screenshot row in 100 ms" within "do: press 21" "screenshot: the system's screenshot started" 150
  killmine
  sleep 0.7
  open -a $APP
  waitfor "resume: back in window $TW" 6
  probe
  chk "no resume row" has "resume: back in window $TW"
  ok
  tst F21
  s0
  goin
  mk
  press 48 cmd
  sleep 0.8
  shot f21
  chk "no command-tab row" has "keys: command-tab.* window $TW"
  chk "no out row" has "out: window $TW"
  chk "no 150 ms row" has "keys: 150 ms later, menu bar on"
  open -a $APP
  sleep 2
  ok
}

# diagnosis, not in ORDER: 12 scrolls of 3 s on the gradient page, counting the seconds in which the glass shows
# under 70 of 120 frames
g_dip() {
  url $PG 4
  local i
  for i in {1..12}; do
    tst D$i
    req "do=leave" 0.2
    goin
    req "do=meter on" 0
    mk
    req "do=scroll 0 -8 4" 5
    req "do=meter off" 0.5
    chk "fewer than 3 meter rows of 110" ge "$(meterok 110 2)" 3
    ok
  done
}
# diagnosis, not in ORDER: one scroll right after a launch. The glass's half-rate mode is set per launch, so run it
# many times, `screen.sh d1 d1 d1 ...`, and count the FAIL rows
g_d1() {
  url $PG 4
  tst D0
  req "do=leave" 0.2
  goin
  req "do=meter on" 0
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  chk "glass: $(since | grep -oE 'canvas: \[screen frames: [0-9]+ new' | grep -oE '[0-9]+' | tr '\n' ' ')" ge "$(meterok 100 2)" 3
  ok
}
g_p0scroll() { # a tall gradient page: every frame of a scroll is new
  url $PG 4
  g01() { # $1 id, $2 least new frames
    req "do=leave" 0.2
    goin
    req "do=meter on" 0
    probe
    local o=$(pv offset) s=$(pv scale)
    mk
    req "do=scroll 0 -8 4" 5
    probe
    req "do=meter off" 0.5
    chk "fewer than 3 meter rows with $2 new and stretch 2" ge "$(meterok $2 2)" 3
    chk "an out row" hasnt "out: window"
    chk "offset moved" same "$(pv offset)" "$o"
    chk "scale changed" same "$(pv scale)" "$s"
    chk "a blurry row" hasnt "blurry: window $TW"
  }
  tst G01
  s0
  g01 G01 114
  ok
  tst G02
  s0
  zoom 70
  clickin
  req "do=meter on" 0
  probe
  o=$(pv offset)
  mk
  req "do=scroll 0 -8 4" 5
  probe
  req "do=meter off" 0.5
  chk "fewer than 3 meter rows of 110" ge "$(meterok 110 2)" 3
  chk "an out row" hasnt "out: window"
  chk "offset moved" same "$(pv offset)" "$o"
  ok
  tst G03
  s0
  wr "do=scale 0.5" "do: scale window" 3 0.6
  zoom 100
  clickin
  req "do=meter on" 1
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  chk "fewer than 3 meter rows of 110" ge "$(meterok 110 2)" 3
  s0
  wr "do=scale 1" "do: scale window" 3 0.6
  ok
  tst G04
  s0
  sz 3
  zoom 100
  g01 G04 110
  ok
  tst G05
  s0
  sz 2
  zoom 100
  g01 G05 110
  s0
  sz 0
  ok
  tst G07
  edgeout
  mouse move tile 0.9 0.5
  sleep 0.4
  probe
  o=$(pv offset)
  mk
  req "do=scroll 0 -6 2" 2.5
  probe
  chk "scroll refused or stopped" hasnt "do: scroll (refused|stopped)"
  chk "offset moved" same "$(pv offset)" "$o"
  ok
  tst G08
  s0
  goin
  activate com.apple.finder
  waitfor "out: window $TW why=other app" 3
  open -a $APP
  waitfor "resume: back in window $TW" 6
  probe
  o=$(pv offset)
  mk
  req "do=scroll 0 -6 2" 2.5
  probe
  chk "scroll refused or stopped" hasnt "do: scroll (refused|stopped)"
  chk "offset moved" same "$(pv offset)" "$o"
  ok
  tst G10
  s0
  zoom 60
  req "do=leave" 0.2
  mouse move view empty
  probe
  o=$(pv offset)
  mk
  req "do=pan 0 -8 2" 2.5
  probe
  chk "pan row K over 5% of M" panok
  chk "offset did not move" diff_ "$(pv offset)" "$o"
  chk "an in row" hasnt "in: window"
  ok
  tst G11
  s0
  zoom 30
  mouse move tile 0.5 0.5
  mk
  req "do=pan 0 -8 2" 2.5
  chk "pan refused" hasnt "do: pan.*refused"
  chk "pan row K over 5% of M" panok
  chk "an in row" hasnt "in: window"
  ok
  tst X05
  s0
  goin
  probe
  o=$(pv offset)
  req "do=scroll 0 -6 1" 0.3
  req "do=leave" 0.1
  mk
  req "do=pan 0 -8 0.5 mid" 1
  probe
  chk "offset moved" same "$(pv offset)" "$o"
  chk "a pan row" hasnt "pan: [0-9]+ events"
  ok
  tst G06
  url $TRELLO 10
  s0
  goin
  req "do=key 53" 1
  req "do=meter on" 1
  mk
  req "do=scroll -6 0 4" 5
  req "do=meter off" 0.5
  shot g06
  print "INFO G06 the page: $(ptitle)" | tee -a $RES
  chk "no meter row of 110" ge "$(meterok 110 99)" 1
  chk "an out row" hasnt "out: window"
  ok
  tst R21
  url $THREE 10
  s0
  goin
  mk
  req "do=meter on" 6
  req "do=meter off" 0.5
  chk "top=W at $(topfps $TW)/s" ge "$(topfps $TW)" 110
  chk "fewer than 3 meter rows of 110" ge "$(meterok 110 99)" 3
  film R21 "0 do=probe" "2000 do=probe"
  ok
  row_g09
  tst R22
  url $PG 4
  openmore 3
  url $PG 4
  s0
  zoom 70
  clickin
  mk
  req "do=scroll 0 -8 4" 5
  chk "top=W at $(topfps $TW)/s" ge "$(topfps $TW)" 110
  chk "slow row of $(slowmax) ms" le "${$(slowmax):-0}" 8
  ok
}

g_p0keys() { # four test windows (N4); the first one's title is testjump, the test window is the newest
  url $JUMPPAGE 3
  openmore 3
  J2=$(others | head -1)
  J3=$(others | sed -n 2p)
  tst K03
  s0
  req "do=go $JT" 1.2
  s0
  mk
  req "do=switcher testjump" 0.8
  press 36
  sleep 1
  req "do=key 0" 0.8
  # a switcher left open makes K04 type into it; K03 leaves the view on the jump window and K04 goes back in first
  req "do=switcher-close" 0.3
  X=$(numin "switcher: go to window [0-9]+" head)
  chk "no switcher go row" has "switcher: go to window [0-9]+, row 1"
  chk "window $X not focused" has "focus: window $X focused|in: window $X|flight: in window $X"
  chk "key not sent to $X" has "do: key 0 to window $X"
  ok
  tst K04
  goin
  s0
  zoom 80
  mk
  mouse double view title
  sleep 0.6
  press 0
  press 11
  press 36
  waitfor "rename: window $TW, field closed" 3
  chk "no field open row" has "rename: window $TW, field open"
  chk "your name not kept" has "rename: window $TW, field closed, your name kept"
  chk "Chrome front while the field was open" hasnt "front: Google Chrome"
  shot k04
  ok
  tst K06
  s0
  goin
  mk
  press 48 opt
  sleep 0.6
  probe
  shot k06
  chk "inside not nil" same "$(pv inside)" nil
  chk "scale $(pv scale) not an all view" le "$(pv scale)" 0.6
  a=$(pv scale)
  press 48 opt
  sleep 0.8
  probe
  chk "focus not W" same "$(pv focus)" $TW
  chk "scale not W's view" ge "$(pv scale)" "$a"
  ok
  tst K07
  s0
  mk
  req "do=go $J2" 1.2
  chk "go refused" has "do: go $J2, window"
  chk "no jump row" has "jump: to window [0-9]+ by key"
  chk "did not take the keyboard" hasnt "did not take the keyboard"
  ok
  tst K08
  s0
  goin
  req "do=click 0.986 0.052" 0.8
  mk
  req "do=go $J2" 1.2
  probe
  chk "no Escape before the jump" has "menu: Escape to Chrome before the jump"
  chk "menus $(pv menus)" same "$(pv menus)" 0
  ok # menus, layer 101: a tooltip (103) comes under a pointer that went in at the landing
  tst R05
  s0
  probe
  mk
  film R05 "0 do=go $J2" "50 do=size 2"
  sleep 2
  probe
  chk "no stream row" has "stream: window $TW"
  chk "a blurry row" hasnt "blurry: window $TW"
  chk "got $(pv got) under want $(pv want)" ge "$(pv got)" "$(pv want)"
  s0
  sz 0
  ok
}

# 14 s after its load a page lost up to 22 of 120 frames a second in a tile with nothing over it, while plain Chrome
# on the screen lost 1 or 2 in 23 s
worst() { print -l -- $@ | sort -rn | head -1; } # the largest of the numbers; nothing for none
g_steady() {
  local n w
  tst C09
  chk "the page is not served" sserve
  url "http://127.0.0.1:8974/s.html" 1
  s0
  goin
  mk
  sleep ${STEADY_S:-22}
  n=($(since | grep -oE 'screen: [0-9]+ frames, [0-9]+ with no new' | awk '{print $4}' | sed 1d))
  bm "frames of 120 with no new picture, second by second" "$n | $(since | grep -oE 'overwritten [0-9]+' | awk '{print $2}' | tr '\n' ' ')pictures replaced | cpu $(since | grep -oE 'cpu=[0-9]+' | tr -d 'cpu=' | tr '\n' ' ')"
  chk "only ${#n} seconds counted" ge ${#n} 18
  w=$(worst $n)
  chk "a second with $w frames without a new picture" le "$w" 2
  ok
  kill $SS 2>/dev/null
}
# This app and Chrome change places while a page paints every frame: no frame is missed from 3 s after it on, for 24
# s. Another app in front meanwhile (somebody at the Mac) fails the row: it says nothing then
g_lateswitch() {
  local n w
  tst C12
  chk "the page is not served" sserve
  url "http://127.0.0.1:8974/s.html" 1
  s0
  goin
  sleep 16
  mk
  open -a $APP
  sleep 0.7
  mouse click tile 0.5 0.3
  sleep 24
  chk "no switch to this app and back" has "front: Chukki"
  chk "Chrome did not come to the front" has "front: Google Chrome"
  chk "another app came to the front" same "$(since | grep 'front: ' | grep -cvE 'front: (Chukki|Google Chrome),')" 0
  n=($(since | grep -oE 'screen: [0-9]+ frames, [0-9]+ with no new' | awk '{print $4}' | sed 1,3d))
  w=$(worst $n)
  press 37
  sleep 0.5
  probe
  bm "frames of 120 with no new picture, from 3 s after the switch" "$n | the page itself: $(ptitle)"
  chk "only ${#n} seconds counted" ge ${#n} 18
  chk "a second with $w frames without a new picture" le "$w" 2
  ok
  kill $SS 2>/dev/null
}
# the header of a page that paints every frame stays where it is, in macOS's pictures and on the glass
headsum() { since | grep "header: $1" | grep -oE "$2 [0-9]+" | awk '{n+=$2} END{print n+0}'; }
headcheck() {
  bm "pictures in which the header moved" "from macOS $(headsum window moved), on the screen $(headsum 'on your screen' moved) | changed by any amount: $(headsum window changed), $(headsum 'on your screen' changed)"
  chk "no header rows" has "header: on your screen"
  chk "the header moved in pictures from macOS" same "$(headsum window moved)" 0
  chk "the header moved on the screen" same "$(headsum 'on your screen' moved)" 0
}
# Four loads: at each one Chrome's status bubble comes and goes, and the fault (an old mark left on one of the
# stream's pictures) is there or not by chance
g_headstill() {
  local i
  tst C10
  chk "the page is not served" sserve
  for i in 1 2 3 4; do
    url "http://127.0.0.1:8974/s.html" 1
    s0
    goin
    sleep 0.5
    req "do=meter on" 1
    mk
    sleep 4
    headcheck
    req "do=meter off" 0.3
  done
  ok
  kill $SS 2>/dev/null
}
# The same with a moving hand: across the page, up over the header and back
g_headhand() {
  local i
  tst C11
  chk "the page is not served" sserve
  url "http://127.0.0.1:8974/s.html" 1
  s0
  goin
  sleep 1
  req "do=meter on" 1
  mk
  for i in 1 2 3; do
    req "do=hand 9 0 60" 0.7
    req "do=hand -9 0 60" 0.7
    req "do=hand 0 -10 60" 0.9
    req "do=hand 0 10 60" 0.9
  done
  sleep 1
  chk "a path of the hand was refused" hasnt "do: hand refused"
  headcheck
  req "do=meter off" 0.3
  ok
  kill $SS 2>/dev/null
}
# The rows of p0menus that open Chrome's three-dot menu, with Chrome's tabs at the side: there is no tab strip, so
# the button is 30 points higher and M01, M02, M07 press the page under it.
g_menubutton() {
  local b="0.986 0.022" j
  url $PG 4
  tst M21
  edgein
  mk
  req "do=click $b" 0
  chk "the menu did not open past the window's edge" waitfor "menu: the picture of window $TW grows to" 2
  sleep 0.4
  chk "no part-of-stage row" has "capture: window $TW part of the stage, over it"
  shot m21
  ok
  tst M22
  for k in {1..7}; do req "do=menukey 125" 0.3; done
  mk
  req "do=menukey 124" 0.4
  probe
  chk "the submenu was not in the picture at once: no spill and no grows row in 50 ms" eval "[[ $(pv spill) == true ]] || within 'do: menukey 124' 'menu: the picture of window $TW grows to' 50"
  chk "a stream change for the submenu" eval "! since | grep -q 'stream: window $TW'"
  shot m22
  ok
  tst M27
  mk
  mouse move tile 1.1 0.3
  sleep 0.5
  chk "out row with the menu open" hasnt "out: window"
  req "do=menukey 53" 0.4
  req "do=menukey 53" 0.8
  mouse move tile 1.1 0.35
  sleep 0.4
  chk "no out row after the menu" has "out: window $TW"
  ok
  tst M28
  openmore 1
  j=$(others | head -1)
  edgein
  req "do=click $b" 0.8
  probe
  chk "no menu" ge "$(pv menus)" 1
  mk
  req "do=go $j" 1.2
  probe
  chk "no Escape before the jump" has "menu: Escape to Chrome before the jump"
  chk "menus $(pv menus)" same "$(pv menus)" 0
  ok
  defaults delete app.chukki.mac noCorner
}
g_p0menus() { # the gradient page: Chrome's own menus, no link under a click
  url $PG 4
  tst M01
  edgein
  mk
  req "do=click 0.986 0.052" 0
  waitfor "menu: the picture of window $TW grows to" 2
  sleep 0.4 # A1: wide on the menu's evidence, already grown
  chk "no part-of-stage row" has "capture: window $TW part of the stage, over it"
  chk "no grows row" has "menu: the picture of window $TW grows to"
  shot m01
  ok
  tst M02
  mk
  for k in {1..7}; do req "do=menukey 125" 0.3; done
  mk
  req "do=menukey 124" 0.4
  probe
  chk "the submenu was not in the picture at once: no spill and no grows row in 50 ms" eval "[[ $(pv spill) == true ]] || within 'do: menukey 124' 'menu: the picture of window $TW grows to' 50"
  chk "a stream change for the submenu: the picture was not grown ahead" eval "! since | grep -q 'stream: window $TW'"
  shot m02
  ok # B10: a submenu needs no stream change
  tst M07
  mk
  mouse move tile 1.1 0.3
  sleep 0.5
  chk "out row with the menu open" hasnt "out: window"
  req "do=menukey 53" 0.4
  req "do=menukey 53" 0.8
  mouse move tile 1.1 0.35
  sleep 0.4
  chk "no out row after the menu" has "out: window $TW"
  ok
  tst M03
  edgein
  req "do=click 0.986 0.052" 0.6
  for k in {1..7}; do req "do=menukey 125" 0.3; done
  mk
  film M03 "0 do=menukey 124" "400 do=menukey 123" "700 do=menukey 124"
  chk "no film row" has "film: [0-9]+ pictures"
  req "do=menukey 53" 0.4
  req "do=menukey 53" 0.8
  ok
  tst M04
  edgein
  req "do=click 0.97 0.5 right" 0.8
  mk # the right-click menu, its first line is Back: a pick that only goes back
  film M04 "0 do=menukey 125" "200 do=menukey 36" "300 do=probe"
  sleep 0.3
  probe
  chk "reach still on" same "$(pv reach)" false
  sleep 0.7
  # A1: every stream change (Tile.setLOD), not only a new pixel size
  chk "$(cnt "reconfig: window $TW\$") stream changes after the pick, not at most 1" le "$(cnt "reconfig: window $TW\$")" 1
  chk "a silence row on a still page" hasnt "stream: window $TW sent nothing 1 s after a new stream"
  chk "$(cnt "capture: window $TW its own surface") own-surface rows, not 1" same "$(cnt "capture: window $TW its own surface")" 1
  ok
  tst M15
  edgein
  req "do=click 0.97 0.5 right" 0.8
  probe
  chk "no menu" ge "$(pv menus)" 1
  mk # B11: a mouse pick on a line past the window's edge
  film M15 "0 do=mouse move tile 1.01 0.515" "300 do=mouse click tile 1.01 0.515" "700 do=probe"
  sleep 0.8 # A2: 0.5 s past the pick, so a late second stream is counted
  chk "$(cnt "reconfig: window $TW\$") stream changes after the pick, not at most 1" le "$(cnt "reconfig: window $TW\$")" 1
  chk "the menu stayed" hasnt "menu: .* past the window .* window $TW.*still"
  ok # LOOK the film: no blank, shifted or old-sized frame
  defaults delete app.chukki.mac noCorner
  url $PG 4
  tst M05
  s0
  zoom 70
  clickin
  mouse click tile 0.986 0.052
  sleep 0.6
  req "do=menukey 53" 0.8
  probe
  chk "Z2: reach $(pv reach)" same "$(pv reach)" false
  chk "Z2: spill shown" same "$(pv spill)" false
  s0
  wr "do=scale 0.5" "do: scale window" 3 0.6
  zoom 100
  clickin
  mouse click tile 0.986 0.052
  sleep 0.6
  req "do=menukey 53" 0.8
  probe
  chk "Ss: reach $(pv reach)" same "$(pv reach)" false
  chk "Ss: spill shown" same "$(pv spill)" false
  s0
  wr "do=scale 1" "do: scale window" 3 0.6
  ok
  tst M06
  s0
  sz 3
  zoom 100 r
  clickin
  probe
  v=$(pv view)
  mk
  mouse right tile 0.97 0.5
  waitfor "menu: the picture of window $TW grows to" 4
  probe
  chk "no grows row" has "menu: the picture of window $TW grows to"
  chk "W moved" same "$(pv view)" "$v"
  shot m06
  req "do=menukey 53" 0.6
  s0
  sz 0
  ok
  tst X15
  s0
  goin
  req "do=click 0.97 0.5 right" 0.8
  mk
  film X15 "0 do=menukey 125" "200 do=menukey 36" "1100 do=probe"
  chk "no own surface row" has "capture: window $TW its own surface"
  ok # A1: a page click no longer goes wide, so the swap back is filmed after a menu pick
  tst Y07
  url $PG 3
  s0
  goin
  mk
  press 13 cmd
  waitfor "closed: window $TW, Chrome said so" 4
  probe
  chk "no closed row in 300 ms" within "do: press 13 cmd" "closed: window $TW, Chrome said so" 300
  chk "inside not nil" same "$(pv inside)" nil
  chk "pointer on the stage" same "$(pv onstage)" false
  sleep 3.2
  chk "ghost tile" hasnt "Chrome asks first"
  TW=
  ok # C7: BREAK-IT 10's 3 s timer brought no closed window back
}

g_p0resize() { # the gradient page with a spinning square (PGA): R14 needs a page that paints
  url $PGA 4
  tst R01
  s0
  goin
  req "do=meter on" 1
  mk
  R01M=$M
  req "do=size 2" 0.3
  probe
  shot r01
  sizechk "820x[0-9]+"
  chk "got $(pv got) under want $(pv want) at 0.3 s" ge "$(pv got)" "$(pv want)"
  sleep 3
  chk "a blurry row" hasnt "blurry: window $TW"
  ok
  tst R14
  M=$R01M
  chk "no meter row of 110 in 1.5 s of is" r14ok
  req "do=meter off" 0.5
  ok
  tst R26
  url $PG 4
  s0
  goin
  sleep 2
  mk
  sleep 2.2
  chk "captured over 20 Mpx/s on a still page at rest (r14: 826)" stillok
  url $PGA 4
  s0
  goin
  ok
  tst R03
  mk
  req "do=size 0" 0.3
  probe
  shot r03
  sizechk "1680x[0-9]+"
  chk "got $(pv got) under want $(pv want)" ge "$(pv got)" "$(pv want)"
  ok
  tst R02
  s0
  zoom 70
  mk
  req "do=size 2" 0.3
  probe
  shot r02
  sizechk "820x[0-9]+"
  chk "got under want" ge "$(pv got)" "$(pv want)"
  sz 0
  ok
  tst R04
  s0
  goin
  for z in 3 1 1024x768; do
    mk
    req "do=size $z" 0.3
    probe
    shot r04-$z
    chk "size $z: no is row" has "size: window $TW is"
    chk "size $z: no stream row" has "stream: window $TW"
    chk "size $z: got under want" ge "$(pv got)" "$(pv want)"
  done
  sz 0
  ok
  tst R06
  s0
  wr "do=scale 0.5" "do: scale window" 3 0.6
  zoom 100
  mk
  req "do=size 2" 0.3
  probe
  chk "px $(pv px) not want $(pv want) wide" same "${$(pv px)%x*}" "$(pv want)"
  sleep 2
  chk "a blurry row" hasnt "blurry: window $TW"
  s0
  wr "do=scale 1" "do: scale window" 3 0.6
  sz 0
  ok
  # at 100% the strip click left no trace; every other strip row zooms to 60 first.
  tst R07
  s0
  zoom 60
  mk
  mouse click view size
  waitfor "size: menu of window $TW" 3
  chk "no size menu row" has "size: menu of window $TW"
  press 125
  press 125
  press 125
  press 36
  waitfor "size: window $TW asked 820x[0-9]+" 4
  chk "no asked 820x" has "size: window $TW asked 820x[0-9]+"
  sz 0
  ok
  tst X09
  s0
  goin
  mk
  film X09 "0 do=size 2" "1900 do=probe"
  chk "no shown row" has "size: window $TW shown at"
  sz 0
  ok
  tst X12
  s0
  goin
  mk
  req "do=size 3" 0.3
  probe
  chk "no asked 390x844" has "size: window $TW asked 390x844"
  chk "tile size $(pv size) is not Chrome's" has "size: window $TW is $(pv size)"
  chk "px $(pv px) not twice the size $(pv size)" same "${$(pv px)%x*}" "$(calc ${${$(pv size)%x*}:-0} \* 2)"
  sz 0
  ok
  tst X13
  s0
  zoom 70
  mouse move view empty
  mk
  film X13 "0 do=size 2" "100 do=pan 0 -2 3" "1000 do=probe"
  probe
  chk "got $(pv got) under want $(pv want) during the pan" ge "$(pv got)" "$(pv want)"
  waitfor "do: pan done" 6
  s0
  sz 0
  ok
  tst X10
  s0
  goin
  mk
  mouse double tile 0.6 0.015
  waitfor "stage: window $TW (is at place|keeps)|size: window $TW sized by Chrome" 6
  sleep 1
  probe
  chk "no stage or size row" has "stage: window $TW (is at place|keeps)|size: window $TW sized by Chrome"
  chk "tile size $(pv size) is not Chrome's" eval "has '(keeps|sized by Chrome to) $(pv size)' || hasnt 'keeps [0-9]|sized by Chrome'"
  chk "a blurry row" hasnt "blurry: window $TW"
  shot x10
  sz 0
  ok
  tst R09
  s0
  zoom 40
  probe
  read x y w h <<<"$(vrect)"
  mk
  MW=1 mouse drag view corner $(fx $(calc $x + $w / 2)) $(fy $(calc $y + $h / 2))
  probe
  chk "no scale row near 50%" has "scale: window $TW at (4[5-9]|5[0-5])%"
  chk "zoom $(pv zoom)" near "$(pv zoom)" 0.5 0.05
  wr "do=undo" "do: undo, " 3 0.3
  probe
  chk "no undo row" has "do: undo, Undo Scale done"
  chk "zoom $(pv zoom) after undo" near "$(pv zoom)" 1 0.01
  chk "a blurry row" hasnt "blurry: window $TW"
  ok
  tst R13
  s0
  goin
  mk
  press 3 ctrl cmd
  waitfor "stage: window $TW is at place" 4
  sleep 0.5
  probe
  chk "no asked out row" has "full screen: window $TW asked out"
  chk "a grows row" hasnt "grows to"
  chk "not at place in 1.5 s" within "full screen: window $TW asked out" "stage: window $TW is at place" 1500
  chk "a blurry row" hasnt "blurry: window $TW"
  ok
}

# the first "N ms" of the last such row
ms() { since | grep -oE "$1" | tail -1 | grep -oE '[0-9]+ ms' | head -1 | tr -d ' ms'; }
bm() { print "BENCH $CUR $1: $2" | tee -a $RES; }
# two points "x,y" at most m apart
close_() { awk -v a="${1%,*}" -v b="${1#*,}" -v c="${2%,*}" -v d="${2#*,}" -v m="$3" 'BEGIN{x=a-c;y=b-d;exit !(x*x+y*y<=m*m)}'; }
nearfull() {
  probe
  read x y w h <<<"$(vrect)"
  chk "$1: scale $(pv scale), not 100%" near "$(pv scale)" 1 0.001
  chk "$1: $x points at the left, $(calc 1728 - $x - $w) at the right" eval "near $x 12 1 && near $(calc 1728 - $x - $w) 12 1"
  chk "$1: in focus" same "$(pv full)" nil
}
full() {
  waitfor "size: window $TW is 1728x" 3
  sleep 0.6
  probe
  read x y w h <<<"$(vrect)"
  chk "$1: the window is $w wide at $x" ge "$w" 1727
  chk "$1: it starts at $x" le "$x" 0
  chk "$1: $h high" ge "$h" 1083
  chk "$1: the toolbar shows ($(pv toolbar))" same "$(pv toolbar)" 0.000
  chk "$1: the map shows" same "$(pv map)" 0.000
  chk "$1: not in focus" same "$(pv full)" "$TW"
}
# macOS can leave the canvas for a floating window (S24), and a run that goes on over the desktop takes the pointer
# and pictures of whatever is there, such as a call.
shown() {
  [[ $(grep 'space: changed' $LOG | tail -1) == *'canvas away'* ]] && {
    say "FAIL $CUR void: macOS left the canvas, look for 'space: changed' and for what came to the front; run stopped"; exit 2
  }; return 0
}
infocus() {
  shown
  probe
  [[ $(pv full) == $TW ]] && return
  s0
  zoom 60
  mk
  mouse click view focus
  full "the focus mark"
  goin
}
row_g09() {
  tst G09
  chk "the page did not load" url $PGF 4
  s0
  goin
  mk
  req "do=key 3" 0
  waitfor "space: changed, canvas shown" 12
  sleep 1
  chk "no canvas shown row" has "space: changed, canvas shown"
  sleep 8
  req "do=scroll 0 -6 2" 2.5
  chk "scroll refused" hasnt "do: scroll (refused|stopped)"
  chk "an out row" hasnt "out: window"
  wr "do=key 3" "space: changed" 8 1
  ok
}
g_g09() { row_g09; } # one row on its own: a failed row is run again alone, not with its group
# Meet's small window is a document picture-in-picture. Opened a second time it comes up on the desktop and macOS
# leaves the canvas for it. A page of our own opens one the same way.
g_dpip() {
  mkdir -p $O/www
  print '<title>none</title><body style="margin:0;height:100vh;background:#dde"><p>click</p><script>let w;onclick=async()=>{try{if(w&&!w.closed){w.close();w=null;document.title="closed";return}w=await documentPictureInPicture.requestWindow({width:300,height:500});w.document.body.style.background="#c84";document.title="open"}catch(e){document.title="no "+e.message}}</script>' >$O/www/pip.html
  python3 -m http.server 8974 --bind 127.0.0.1 --directory $O/www >/dev/null 2>&1 &
  local ps=$!
  sleep 1
  url http://127.0.0.1:8974/pip.html 4
  s0
  goin
  tst S24
  mk
  mouse click tile 0.3 0.4
  sleep 4
  probe
  chk "no small window: $(ptitle)" eval "[[ '$(ptitle)' == *open* ]]"
  shot s24a
  mouse click tile 0.3 0.4
  sleep 1.5
  probe
  [[ $(ptitle) == *open* ]] && {
    mouse click tile 0.3 0.4
    sleep 1.5
    probe
  }
  chk "it did not close: $(ptitle)" eval "[[ '$(ptitle)' == *closed* ]]"
  mk
  mouse click tile 0.3 0.4
  sleep 4
  probe
  chk "no second small window: $(ptitle)" eval "[[ '$(ptitle)' == *open* ]]"
  chk "macOS left the canvas" hasnt "space: changed, canvas away"
  hasnt "space: changed, canvas away" && shot s24b
  ok
  kill $ps 2>/dev/null
}
g_edge() { # the rows of p0full at the top and bottom edge in focus
  [[ -n $SZ ]] || {
    url $SY 4
    defaults write $DOM focusHints -int 2
    s0
    probe
    SZ=$(pv size)
  } # on its own
  tst Z05
  infocus
  mouse move tile 0.5 0.9
  mk
  req "do=hand 0 14 20 past" 0.4
  waitfor "bars: up" 1
  probe
  chk "no bars at rest at the bottom edge" has "bars: up"
  sleep 0.3
  probe
  chk "the toolbar is at $(pv toolbar)" same "$(pv toolbar)" 1.000
  chk "the map is at $(pv map)" same "$(pv map)" 1.000
  shot z05
  sleep 2
  probe
  chk "they went with the pointer at the edge" same "$(pv toolbar)" 1.000
  ok
  tst Z06
  mk
  mouse move tile 0.5 0.4
  sleep 0.5
  probe
  chk "they stay over the page" has "bars: down"
  chk "the toolbar is at $(pv toolbar)" same "$(pv toolbar)" 0.000
  ok
  # Z07: a hand that comes to the top edge and rests there is enough, and the pointer does not move by itself
  tst Z07
  infocus
  mouse move tile 0.5 0.03
  probe
  q=$(pv seen)
  mk
  req "do=hand 0 -4 10 past" 0.6
  probe
  p=$(pv seen)
  chk "no title at rest at the top edge" same "$(pv head)" true
  chk "the pointer moved by itself from $q to $p" close_ "${q%,*},0" "${p%,*},0" 3
  chk "it is at $p" le "${p#*,}" 60
  shot z07
  mk
  mouse move tile 0.5 0.5
  sleep 1.8
  probe
  chk "the title stays over the page" same "$(pv head)" false
  chk "not back in" same "$(pv inside)" "$TW"
  ok
  # Z20: the page's own tabs beside the title stay the page's
  tst Z20
  infocus
  mouse move tile 0.2 0.03
  mk
  req "do=hand 0 -4 10 past" 0.6
  mouse move tile 0.2 0.02
  probe
  chk "no title" same "$(pv head)" true
  chk "the page's tabs are not reached beside the title" same "$(pv inside)" "$TW"
  chk "put back" hasnt "where you saw it"
  mouse move tile 0.2 0.001
  sleep 0.4
  mouse move tile 0.22 0.001
  probe
  chk "the top points are not the canvas's with the title out" same "$(pv inside)" nil
  mk
  mouse click tile 0.22 0.001
  sleep 0.6
  probe
  chk "the click did not go into the page" has "in: window $TW .*click=true"
  chk "a click at the very top beside the title was lost" same "$(pv head)" false
  chk "not in the page after it" same "$(pv inside)" "$TW"
  mouse move tile 0.5 0.5
  sleep 0.5
  ok
  tst Z14
  infocus
  mouse move tile 0.5 0.03
  req "do=hand 0 -4 10 past" 0.6
  mouse click view barmenu
  sleep 0.5
  chk "no menu on the name" has "menu: window $TW, its title in focus"
  shot z14
  press 53
  mouse move view leave
  mk
  MW=0.1 mouse click view leave
  waitfor "focus: over for window $TW" 2
  waitfor "size: window $TW is $SZ" 3
  sleep 0.6
  nearfull "the way out on the title"
  chk "Chrome's window is $(pv size), was $SZ" same "$(pv size)" "$SZ"
  chk "blurry" hasnt "blurry: window $TW"
  ok
}
# the two ways to see a window: a click on the title = near full, 12 points around; the focus mark = edge to edge,
# the title at the top edge, toolbar and map at the bottom edge
g_p0full() {
  url $SY 4
  local b p q
  defaults write $DOM focusHints -int 2
  tst Z01
  s0
  probe
  SZ=$(pv size)
  zoom 30
  mk
  mouse click view title
  waitfor "flight: in window $TW" 2
  waitfor "focus: window $TW|front: Google Chrome" 1
  nearfull "after a click on the title"
  chk "the keyboard is not in it" same "$(pv focus)" "$TW"
  chk "Chrome's window got a new size: $(pv size), was $SZ" same "$(pv size)" "$SZ"
  b=$(ms "flight: in window $TW, [0-9]+ ms")
  bm "title click to near full" "$b ms, $(since | grep -oE 'slow frames [0-9]+' | tail -1)"
  chk "in after $b ms" le "$b" 450
  shot z01
  ok
  tst Z02
  probe
  o=$(pv offset)
  mk
  req "do=scroll 0 -8 1" 1.6
  probe
  chk "the canvas moved by the scroll: $(pv offset), was $o" same "$(pv offset)" "$o"
  chk "a pan row" hasnt "pan: [0-9]+ events"
  chk "the page did not scroll: $(ptitle)" diff_ "$(ptitle)" "sy=0"
  ok
  tst Z03
  s0
  zoom 30
  mk
  MW=0.05 mouse click view title
  req "do=pan 0 -8 1.5" 2.2
  nearfull "a scroll in the flight"
  chk "a pan row" hasnt "pan: [0-9]+ events"
  ok
  # Z13: at each edge and corner of a window near full the pointer is the canvas's 4 points before Chrome's resize
  # border; a drag there scales the tile and leaves Chrome's window alone
  tst Z13
  s0
  goin
  probe
  SZ=$(pv size)
  read x y w h <<<"$(vrect)"
  for e in "-20 0" "20 0" "0 20"; do
    goin
    mouse move tile 0.5 0.5
    mk
    req "do=hand ${e% *} ${e#* } 48 past" 1.2
    probe
    chk "the pointer is still in Chrome past the edge $e" same "$(pv inside)" nil
  done
  mk
  mouse drag view corner $(fx $(calc $x + $w \* 0.7)) $(fy $(calc $y + $h \* 0.7))
  sleep 0.5
  probe
  chk "no scale row" has "scale: window $TW at (6[5-9]|7[0-5])%"
  chk "Chrome's own window changed: $(pv size), was $SZ" same "$(pv size)" "$SZ"
  shot z13
  wr "do=undo" "do: undo, " 3 0.3
  ok
  tst Z04
  s0
  zoom 60
  probe
  SZ=$(pv size)
  mk
  mouse click view focus
  waitfor "focus: window $TW fills" 1
  waitfor "flight: in window $TW" 2
  b=$(ms "flight: in window $TW, [0-9]+ ms")
  full "the focus mark"
  bm "focus mark to edge to edge" "$b ms"
  shot z04
  goin
  probe
  # the pointer reaches all four edges of your screen and never Chrome's border; no jump: what you see moves as the hand
  for e in "-30 0" "30 0" "0 -30"; do
    mouse move tile 0.5 0.5
    mk
    req "do=hand ${e% *} ${e#* } 40 past" 1
    probe
    chk "the edge $e left the window" same "$(pv full)" "$TW"
  done
  ok
  g_edge
  # Z21: in one zoom the clock only grows
  tst Z21
  infocus
  probe
  chk "a clock over the page: $(pv clock)" same "$(pv clock)" 0.0
  b=$(pv clockturns)
  press 48 opt
  sleep 1
  probe
  chk "the clock changed its mind $(($(pv clockturns) - b)) times" le $(($(pv clockturns) - b)) 1
  bm "clock after the overview" "$(pv clock)"
  shot z21
  press 48 opt
  full "Option-Tab again"
  ok
  tst Z08
  infocus
  mk
  press 48 opt
  waitfor "flight: to all windows" 2
  bm "out by Option-Tab" "$(ms 'flight: to all windows, [0-9]+ ms') ms, $(since | grep -oE 'slow frames [0-9]+' | tail -1)"
  waitfor "size: window $TW is $SZ" 3
  mk
  press 48 opt
  full "Option-Tab again"
  req "do=fingers tap4" 1.2
  probe
  chk "four fingers did not leave" same "$(pv full)" nil
  ok
  # Z15. The pointer stays where the hand left it, through the whole way.
  tst Z15
  s0
  goin
  mouse move tile 0.4 0.5
  probe
  p=$(pv seen)
  mk
  req "do=fingers tap4" 1.2
  probe
  q=$(pv seen)
  chk "four fingers moved the pointer from $p to $q" close_ "$p" "$q" 3
  mouse move view middle
  probe
  p=$(pv seen)
  mk
  mouse click view middle
  req "do=hand 1 0 10" 0.2
  sleep 1.5
  probe
  q=$(pv seen)
  chk "the click on a window moved the pointer from $p to $q" close_ "$p" "$q" 16
  chk "put back" hasnt "where you saw it"
  chk "not in the window" same "$(pv focus)" "$TW"
  ok
  tst Z16
  infocus
  mk
  press 36 opt ctrl
  waitfor "focus: over for window $TW" 1
  waitfor "size: window $TW is $SZ" 3
  sleep 0.5
  nearfull "Control-Option-Return"
  press 36 opt ctrl
  full "Control-Option-Return again"
  ok
  tst Z17
  infocus
  probe
  read x y w h <<<"$(vrect)"
  mk
  mouse drag view corner $(fx $(calc $w \* 0.6)) $(fy $(calc $h \* 0.55))
  waitfor "size: window $TW is $SZ" 3
  sleep 0.6
  probe
  read x y w h <<<"$(vrect)"
  chk "still in focus" same "$(pv full)" nil
  chk "Chrome's window is $(pv size), not its own $SZ" same "$(pv size)" "$SZ"
  chk "its title is above the screen at $y" ge "$y" 28
  shot z17
  wr "do=undo" "do: undo, " 3 0.3
  req "do=zoom 100"
  ok
  tst Z09
  s0
  zoom 60
  mk
  req "do=pinch 1.75" 1.4
  chk "no window caught by the pinch" has "pinch: into window $TW"
  nearfull "a pinch to 100%"
  ok
  g_paste
  # Z19: an Option-drag in a page stays the page's
  tst Z19
  url 'data:text/html,<title>wait</title><body%20style="margin:0;height:100vh;user-select:none"%20onmousedown="window.m=0"%20onmousemove="window.m++"%20onmouseup="document.title=`moves=`+window.m">' 3
  s0
  goin
  req "do=mods 3 opt" 0.4
  mouse drag tile 0.4 0.5 0.5 0.6
  sleep 0.8
  probe
  t=$(ptitle)
  chk "an Option-drag gave the page: $t" ge "${${t#moves=}%% *}" 10
  sleep 2.5
  ok
  tst Z11
  url $PG 3
  infocus
  req "do=meter on" 0
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  chk "fewer than 3 meter rows of 110" ge "$(meterok 110 2)" 3
  bm "scroll in focus" "$(meteravg canvas) of 120 on the glass"
  ok
  # Z12: Chrome's menus stay on your screen in focus (every submenu of the three-dot menu opened past the screen's
  # right edge, a right-click menu past its bottom)
  tst Z12
  url $PG 3
  infocus
  sleep 1
  chk "not in the corner" grep -q "stage: window $TW to the corner" $LOG
  req "do=click 0.986 0.052" 1
  for k in {1..7}; do req "do=menukey 125" 0.2; done
  req "do=menukey 124" 0.8
  probe
  shot z12
  chk "fewer than 2 menus: $(pv menus)" ge "$(pv menus)" 2
  chk "a submenu goes $(pv popout) points past the screen" le "$(pv popout)" 8
  req "do=menukey 53" 0.3
  req "do=menukey 53" 0.6
  mk
  req "do=click 0.97 0.97 right" 0.8
  probe
  shot z12b
  chk "no right-click menu" ge "$(pv menus)" 1
  : the 67 points are the empty shadow margin of a menu of the Mac, seen in z12b.png
  chk "the right-click menu goes $(pv popout) points past the screen" le "$(pv popout)" 80
  chk "the picture grew: a stream change" hasnt "grows to"
  req "do=menukey 53" 0.6
  s0
  ok
}
g_paste() { # only Z18 of p0full
  url $SY 4
  defaults write $DOM focusHints -int 2
  # Z18. Only the place of that app's window is read, never its content.
  shelf() { swift -e 'import CoreGraphics; let m = CGDisplayBounds(CGMainDisplayID()); for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [] where (w["kCGWindowOwnerName"] as? String) == "Paste" && (w["kCGWindowLayer"] as? Int ?? 0) != 25 { if let b = w["kCGWindowBounds"] as? [String: CGFloat], b["Height"]! > 60, w["kCGWindowAlpha"] as? Double ?? 1 > 0.02 { print(m.contains(CGPoint(x: b["X"]! + b["Width"]! / 2, y: b["Y"]! + b["Height"]! / 2)) ? "main" : "hidden", Int(b["X"]!), Int(b["Y"]!), Int(b["Width"]!), Int(b["Height"]!), "alpha", w["kCGWindowAlpha"] as? Double ?? 1) } }' 2>/dev/null | tail -1; }
  for m in near focus; do
    tst Z18$m
    if pgrep -x Paste >/dev/null; then
      s0
      goin
      [[ $m == focus ]] && infocus
      mouse move tile 0.4 0.5
      probe
      p=$(pv seen)
      mk
      press 9 shift cmd
      sleep 0.8
      b=$(shelf)
      chk "the shelf is on the ${b:-no} screen" same "${b%% *}" main
      probe
      q=$(pv seen)
      chk "the pointer moved from $p to $q" close_ "$p" "$q" 3
      chk "the window lost the pointer" eval '[[ $(pv inside) == $TW || $(pv away) == $TW ]]'
      press 9 shift cmd
      sleep 1.5
      b=$(shelf)
      chk "the shelf did not close: $b" eval '[[ -z $b ]]'
      [[ -n $b ]] && press 53
      ok
    else print "SKIP $CUR Paste is not running" | tee -a $RES; fi
  done
}
g_p0hand() { # A steady hand must give steady steps, and a push at an edge must not cost frames
  url $SY 4
  local v l
  tst E27
  s0
  goin
  for v in "150 60" "600 200" "1200 300"; do
    mouse move tile 0.15 0.3
    sleep 0.3
    mk
    req "do=stroke $v 1" 1.6
    l=$(since | grep -oE 'steps: .*' | tail -1)
    print "BENCH E27 hand ${v% *} pt/s: $l" | tee -a $RES
    chk "steps are uneven at ${v% *}: $l" le "$(print $l | grep -oE 'mean [0-9]+' | tr -dc 0-9)" 2
  done
  ok
  # E29: a window dragged by its title and by its corner moves once a frame, as the canvas does, not once per mouse event
  tst E29
  s0
  zoom 60
  for w in title corner; do
    v=400
    [[ $w == corner ]] && v=-400
    mk
    req "do=stroke $v 120 0.8 $w" 1.6
    l=$(since | grep -oE 'steps: .*' | tail -1)
    print "BENCH E29 $w drag: $l" | tee -a $RES
    chk "no steps in the $w drag: $l" has "steps: [0-9]"
    chk "steps are uneven in the $w drag: $l" le "$(print $l | grep -oE 'mean [0-9]+' | tr -dc 0-9)" 1
    s0
    zoom 60
  done
  ok
  # E30: a drag of the empty canvas let go at speed keeps going instead of stopping dead
  tst E30
  s0
  zoom 60
  n=0
  for i in 1 2 3 4 5; do
    mk
    req "do=stroke 900 0 0.4 empty" 1.2
    since | grep -q "coast: " && ((n++))
    s0
    zoom 60
  done
  print "BENCH E30 a drag let go at 900 pt/s coasts: $n of 5" | tee -a $RES
  chk "only $n of 5 releases coasted" le $((5 - n)) 0
  ok
  # E31: Rename in focus: the name strip is off the screen there, so focus ends and the field opens in sight
  tst E31
  s0
  infocus
  mk
  req "do=rename" 1.6
  l=$(since | grep -oE "rename: window [0-9]+, field open at .*" | tail -1)
  chk "no name field in sight: $l" has "field open at [0-9,x ]+ in sight"
  press 53
  sleep 0.4
  ok
  tst E28
  s0
  zoom 60
  mouse click view focus
  sleep 1.5
  goin
  mouse move tile 0.5 0.5
  mk
  req "do=hand -14 0 90 past" 1.2
  req "do=hand 14 0 180 past" 2
  print "BENCH E28 slow rows at the side edges: $(since | grep -oE 'slow: (warp[^0-9]*|pointer|tick|commit) [0-9.]+' | sort | uniq -c | tr '\n' ';')" | tee -a $RES
  s0
  ok
}
# the first click in a window always reaches its page (P04: a lost one brought Chukki to the front instead)
g_p0click() {
  local i CLK='data:text/html,<title>wait</title><body%20style="margin:0;height:100vh"%20onmousedown="document.title=`got`">x'
  tst E24
  for i in 1 2 3 4 5; do
    ((i > 1)) && openmore 1
    url "$CLK" 2
    s0
    goin
    mk
    mouse click tile 0.3 0.3
    sleep 0.8
    probe
    print "INFO E24 $i: place $(grep -oE "window $TW is at place [0-9]+" $LOG | tail -1 | grep -oE '[0-9]+$'), page $(ptitle), front rows $(cnt 'front: Chukki')" | tee -a $RES
    chk "click $i did not reach the page: $(ptitle)" same "$(ptitle)" got
    chk "click $i: Chukki came to the front" hasnt "front: Chukki"
  done
  ok
  tst E25
  vserve
  local w=$TW
  openmore 1
  url http://127.0.0.1:8973/v.html 3
  s0
  req "do=go $JT" 1.5
  req "do=close $w" 1
  waitfor "closed: window $w" 5
  s0
  goin
  mk
  mouse click tile 0.3 0.3
  sleep 1.5
  chk "the video page did not get it: $(wtitle $TW)" same "${$(wtitle $TW)%% *}" playing
  chk "Chukki came to the front" hasnt "front: Chukki"
  kill $VS
  ok # after the window in front of it was closed, as P04
  tst E26
  url "$CLK" 2
  s0
  goin
  zoom 50
  mk
  MW=1.2 mouse drag view title 0.4 0.3
  goin
  mouse click tile 0.3 0.3
  sleep 0.8
  probe
  chk "the click after a drag of the window's title did not reach the page: $(ptitle)" same "$(ptitle)" got
  url "$CLK" 2
  s0
  goin
  zoom 50
  mk
  mouse right view title
  sleep 0.5
  press 53
  sleep 0.4
  goin
  mouse click tile 0.3 0.3
  sleep 0.8
  probe
  chk "the click after a right-click menu did not reach the page: $(ptitle)" same "$(ptitle)" got
  ok
}
# Pictures of every surface, for the design review. No checks.
g_looks() {
  local th i
  openmore 1
  s0
  for th in Graphite Paper; do
    req "theme=$th" 1.5
    zoom 50
    mouse right view title
    sleep 0.5
    shot look-$th-menu
    press 53
    sleep 0.4
    mouse click view plus
    sleep 0.5
    shot look-$th-plus
    press 53
    sleep 0.4
    mouse click view keys
    sleep 0.8
    shot look-$th-keys
    press 53
    sleep 0.4
    s0
    zoom 60
    mouse click view focus
    sleep 1.5
    goin
    mouse move tile 0.5 0.97
    req "do=hand 0 6 70 past" 0.6
    shot look-$th-focus
    mouse move tile 0.5 0.03
    req "do=hand 0 -4 12 past" 0.8
    shot look-$th-focus-title
    s0
    for i in appearance canvas shortcuts general; do
      req "open=settings $i" 1
      shot look-$th-$i
    done
    press 13 cmd
    sleep 0.6
  done
  req "theme=Graphite" 1
  req "do=switcher" 0.8
  shot look-switcher
  req "do=switcher-close" 0.4
  req "do=toast $(print -r -- 'Push against the bottom edge for the tools')" 0.6
  shot look-toast
  pass looks
}
# Every way in and out of a window, 5 times each: the median and the worst. INFO rows only, kept in
g_bench() {
  local i l w v
  typeset -A A
  med() { print -l ${=1} | sort -n | awk '{a[NR]=$1} END{printf "median %s, worst %s (%d times)", a[int((NR+1)/2)], a[NR], NR}'; }
  fl() {
    l=$(since | grep -oE "flight: $1[^|]*" | tail -1)
    A[$2.t]+=" $(print $l | grep -oE '[0-9]+ ms, 95' | grep -oE '^[0-9]+')"
    A[$2.s]+=" $(print $l | grep -oE 'after -?[0-9]+' | grep -oE '[0-9]+$')"
    A[$2.f]+=" $(print $l | grep -oE '[0-9]+$')"
  }
  openmore 1
  w=$TW
  url $PG 3
  for i in 1 2 3 4 5; do
    s0
    zoom 30
    mk
    mouse click view title
    sleep 0.6
    fl "in window $w" "title click"
    mk
    press 48 opt
    sleep 1
    fl "to all windows" "Option-Tab out"
    mk
    press 48 opt
    sleep 1
    fl "in window" "Option-Tab in"
    mk
    req "do=go $((i % 2 ? JT - 1 : JT))" 1.2
    fl "in window" "jump to a window"
    req "do=go ${JT:-7}" 1.2
    s0
    zoom 60
    mk
    mouse click view focus
    sleep 1.2
    fl "in window" "focus mark"
    goin
    mouse move tile 0.5 0.03
    mk
    req "do=hand 0 -4 12 past" 0.8
    mk
    MW=0.1 mouse click view leave
    sleep 1.2
    fl "in window" "Exit focus"
    s0
    zoom 60
    mk
    req "do=pinch 1.9" 1.2
    fl "in window" "pinch in"
  done
  for i in "title click" "Option-Tab in" "jump to a window" "pinch in" "Option-Tab out" "focus mark" "Exit focus"; do print "BENCH $i: 95 % there ms $(med "$A[$i.s]"); settled ms $(med "$A[$i.t]"); late frames $(med "$A[$i.f]")" | tee -a $RES; done
  for i in 1 2 3; do
    mk
    openmore 1
    sleep 1
    since | grep -E "open:|new: window|picture: window|stage: window .* is at|flight" | cut -c1-120 >$O/bench-open-$i.txt
    v=$(since | grep -oE "sent to the hidden display [0-9]+ ms" | head -1 | grep -oE '[0-9]+')
    A[open]+=" $v"
    w=$TW
    mk
    req "do=close $w" 0
    waitfor "closed: window $w" 5
    A[close]+=" $(since | awk -v w=$w '$0~"close: window "w {a=$1+0} $0~"closed: window "w && !b {b=$1+0} END{printf "%d",(b-a)*1000}')"
    sleep 1
  done
  print "BENCH new window on the stage: ms $(med "$A[open]")\nBENCH close, until Chrome's window is gone: ms $(med "$A[close]")" | tee -a $RES
  s0
  goin
  sleep 4
  mk
  sleep 8
  print "BENCH reading a still page, 8 s: cpu $(med "$(since | grep -oE 'cpu=[0-9]+' | grep -oE '[0-9]+' | tr '\n' ' ')") % of one core; captured $(med "$(since | grep -oE 'captured=[0-9]+' | grep -oE '[0-9]+' | tr '\n' ' ')") Mpx/s; memory $(med "$(since | grep -oE 'mem=[0-9]+' | grep -oE '[0-9]+' | tr '\n' ' ')") MB" | tee -a $RES
  req "do=meter on" 0
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  print "BENCH scroll: $(meteravg canvas) of 120 on the glass; cpu $(med "$(since | grep -oE 'cpu=[0-9]+' | grep -oE '[0-9]+' | tr '\n' ' ')") %" | tee -a $RES
  pass bench
}
g_p0bars() {
  tst T01
  s0
  zoom 60
  mk
  mouse click view plus
  sleep 0.6
  chk "no menu open row" has "menu: open, [0-9]+ lines"
  press 53
  sleep 0.4
  chk "no menu closed row" has "menu: closed"
  chk "new-window menu slow" hasnt "slow: new-window menu"
  ok # BREAK-IT 6
  tst T02
  s0
  zoom 60
  goin
  mk
  mouse click view all
  sleep 1
  probe
  chk "inside not nil" same "$(pv inside)" nil
  chk "scale $(pv scale) not an all view" le "$(pv scale)" 0.9
  ok
  tst T03
  s0
  zoom 60
  mk
  mouse click view arrange
  waitfor "arrange: " 4
  chk "no arrange row" has "arrange: "
  mouse right view arrange
  sleep 0.6
  chk "no layout menu" has "menu: open"
  press 125
  press 36
  for i in {1..40}; do
    (($(cnt "arrange: ") >= 2)) && break
    sleep 0.1
  done
  chk "fewer than 2 arrange rows" ge "$(cnt "arrange: ")" 2
  wr "do=undo" "do: undo, " 3 0.3
  wr "do=undo" "do: undo, " 3 0.3
  ok
  tst T04
  s0
  zoom 60
  mk
  mouse click view goto
  waitfor "modal: switcher open" 3
  chk "no switcher" has "modal: switcher open"
  req "do=switcher-close" 0.4
  ok
  tst T05
  s0
  zoom 60
  mk
  mouse click view keys
  waitfor "shortcuts: sheet open" 3
  chk "no sheet" has "shortcuts: sheet open"
  mouse click view keys
  sleep 0.6
  probe
  chk "sheet still open" same "$(pv modal)" nil
  ok
  tst T08
  s0
  zoom 60
  for x in Paper Glass Halftone Void Graphite; do
    mk
    req "theme=$x" 0
    waitfor "theme: $x" 4
    sleep 0.7
    chk "no theme row for $x" has "theme: $x"
    shot t08-$x
  done
  ok
  tst T06
  s0
  zoom 60
  mk
  mouse click view gear
  sleep 1.2
  probe
  chk "no Settings window" ge "$(pv windows)" 1
  shot t06
  ok # last: Settings stays open until the quit
}

MINI='data:text/html,<title>mini</title><body%20style="margin:0;background:white"><canvas%20id=c%20width=960%20height=540%20style="margin:40px"></canvas><p>text</p><script>let%20x=c.getContext(`2d`),n=0,a;(function%20f(){x.fillStyle=`hsl(${n++%25360},90%25,50%25)`;x.fillRect(0,0,960,540);x.fillStyle=`black`;x.font=`200px%20sans-serif`;x.fillText(n,200,330);requestAnimationFrame(f)})();onclick=()=>{if(a)return;a=new%20AudioContext;let%20o=a.createOscillator(),g=a.createGain();g.gain.value=0.004;o.connect(g);g.connect(a.destination);o.start()}</script>'
# vserve: a page with a real video (30 s, a quiet tone) on this Mac only, as on any site; its title says playing or
# stopped
vserve() {
  mkdir -p $O/www
  [[ -f $O/www/v.webm ]] || ffmpeg -v error -y -f lavfi -i "testsrc2=size=960x540:rate=30:duration=30" -f lavfi -i "sine=frequency=220:duration=30" -filter:a "volume=0.02" -c:v libvpx -b:v 600k -c:a libopus $O/www/v.webm
  print '<title>ready</title><body style="margin:0;background:white"><video id=v src=v.webm loop width=960 height=540 style="margin:40px"></video><p>text</p><script>v.onplay=()=>document.title="playing x";v.onpause=()=>document.title="stopped x";onclick=()=>v.play()</script>' >$O/www/v.html
  python3 -m http.server 8973 --bind 127.0.0.1 --directory $O/www >/dev/null 2>&1 &
  VS=$!
  sleep 1
}
# a window's title, from macOS
wtitle() { swift -e 'import CoreGraphics; for w in (CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]]) ?? [] where (w["kCGWindowNumber"] as? Int) == '$1' { print(w["kCGWindowName"] ?? "") }' 2>/dev/null; }
g_p0mini() { # a window that plays a video and leaves the view stays in sight as a small live picture
  local w
  tst P01
  s0
  goin
  chk "the page did not load" url $MINI 4
  w=$TW
  s0
  goin
  mouse click tile 0.3 0.3
  waitfor "media: window $w audio" 14
  chk "no sound seen" has "media: window $w audio"
  waitfor "mini: window $w plays a video" 6
  # it takes 4 s; a fixed 4 s wait left the window at that very moment
  chk "the video was not found within 6 s of its sound" has "mini: window $w plays a video"
  openmore 1
  waitfor "mini: shows window $w" 6
  chk "no small picture after you left the window" has "mini: shows window $w"
  sleep 3
  probe
  shot p01
  chk "the small picture does not move: $(pv mini)" ge "${$(pv mini)#*:}" 40
  s0
  mouse click view mini
  sleep 1.5
  probe
  chk "a click did not go to the window" has "mini: to window $w"
  chk "the keyboard is not in it: $(pv focus)" same "$(pv focus)" "$w"
  chk "it stayed while the window is in view" has "mini: gone"
  ok
  since | grep -oE "mini: the video of window $w is at .*" | tail -1 | sed 's/^/INFO P01 /' | tee -a $O/results.txt
  # P02: closed by its mark it stays away; not shown for a window with sound and no moving picture is watchMini's
  # rule (videoAt)
  tst P02
  mk
  openmore 1
  waitfor "mini: shows window $w" 6
  s0
  mouse move view mini
  mouse click view minix
  chk "the mark did not close it" has "mini: closed"
  mk
  sleep 4
  chk "it came back by itself" hasnt "mini: shows"
  ok
  # P03: only the video shows, 16 to 9 and no page around it; a flick takes it to the other side, an edge sizes it
  # with its shape kept, and both are remembered
  local b0 b1
  mb() { pv minibox | tr ',' ' '; }
  tst P03
  req "do=menuitem goVideo" 1.5
  s0
  sleep 2
  mk
  openmore 1
  waitfor "mini: shows window $w" 6
  sleep 4
  probe
  b0=($(mb))
  shot p03
  chk "no video found in the page" grep -qE -- "mini: the video of window $w is at 0\.0[0-9]+,0\.[0-9]+ 0\.5[0-9]+x0\.[0-9]+" $LOG
  chk "its shape is ${b0[3]}x${b0[4]}, not 16:9" near "$(calc "${b0[3]}/${b0[4]}")" 1.778 0.03
  zoom 60
  for i in 1 2; do
    MW=1 mouse drag view mini 0.2 0.8
    MW=1 mouse drag view mini 0.9 0.1
    # after a quiet time the first 2 to 3 drags have late frames while the window server speeds up (9, 7, 6, then 0
    # late of 48, five times); a hand does that before it presses
  done
  MW=1 mouse drag view mini 0.2 0.8
  probe
  print "BENCH P03 video picture drag: $(since | grep -oE "dragged [0-9].*late"); the first one after the launch: $(grep -oE "dragged [0-9].*late" $LOG | head -1)" | tee -a $RES
  chk "the drag was not smooth: $(numin "dragged .* late")" le "$(numin "dragged .* late")" 1
  b1=($(mb))
  chk "the drag did not take it to the left: ${b1[1]}" le "${b1[1]}" 16
  chk "the canvas moved with it" hasnt "pan: "
  MW=1 mouse drag view mini 0.9 0.1
  probe
  b1=($(mb))
  chk "the drag did not take it back: ${b1[1]} ${b1[2]}, was ${b0[1]} ${b0[2]}" same "${b1[1]} ${b1[2]}" "${b0[1]} ${b0[2]}"
  MW=1 mouse drag view miniedge 0.78 0.8
  probe
  b0=($(mb))
  mk
  MW=1 mouse drag view miniedge 0.5 0.8
  probe
  b1=($(mb))
  chk "its edge did not size it: ${b1[3]}, was ${b0[3]}" ge "${b1[3]}" $((b0[3] + 60))
  chk "its shape went: ${b1[3]}x${b1[4]}" near "$(calc "${b1[3]}/${b1[4]}")" 1.778 0.03
  print "BENCH P03 video picture resize: $(since | grep -oE "sized [0-9].*late")" | tee -a $RES
  shot p03b
  mouse right view mini
  sleep 0.4
  chk "no menu on it" has "menu: mini"
  press 53
  sleep 0.3
  ok
  # P04: its button stops the video and starts it again (the Mac's Play key), the picture stays while it is
  # stopped; control-option-V goes to the window. The video comes from this Mac.
  # The key is pressed only while the page says it plays: with nothing playing macOS would start Music.
  tst P04
  req "do=menuitem goVideo" 1.5
  vserve
  url http://127.0.0.1:8973/v.html 3
  req "do=close $w" 1
  waitfor "closed: window $w" 5
  w=$TW
  s0
  goin
  mouse click tile 0.3 0.3
  waitfor "media: window $w audio" 12
  print "INFO P04 the page after the click: $(wtitle $w)" >>$O/results.txt
  shot p04a
  sleep 5
  s0
  mk
  openmore 1
  waitfor "mini: shows window $w" 8
  chk "no small picture" has "mini: shows window $w"
  sleep 2
  mouse move view mini
  sleep 0.4
  shot p04
  wt() { wtitle $w; }
  if [[ $(wt) == playing* ]]; then
    mouse click view miniplay
    sleep 1.5
    chk "the button did not stop it: $(wt)" same "${$(wt)%% *}" stopped
    sleep 13
    probe
    chk "the picture went while stopped: $(pv mini)" same "${$(pv mini)%%:*}" "$w"
    mouse move view mini
    mouse click view miniplay
    sleep 1.5
    chk "the button did not start it: $(wt)" same "${$(wt)%% *}" playing
  else chk "the page does not play: $(wt)" false; fi
  mk
  press 9 ctrl opt
  sleep 1.5
  probe
  chk "control-option-V did not go to the window" has "mini: to window $w"
  chk "the keyboard is not in it: $(pv focus)" same "$(pv focus)" "$w"
  kill $VS
  ok
}
# What the whole Mac pays, from each process's own clock (ps time), not from a sampled percent: at rest for 20 s and
# in a 6 s scroll, with 1, 12, 30 and LOADMAX windows. Rows LOAD, no checks: for a comparison of two builds
g_load() {
  local n k
  cpus() { ps -A -o time=,comm= | awk 'function s(t,a,n){n=split(t,a,":"); return n==3 ? a[1]*3600+a[2]*60+a[3] : a[1]*60+a[2]} /Chukki$/{t+=s($1)} /WindowServer$/{w+=s($1)} /replayd$/{r+=s($1)} /Google Chrome/{c+=s($1)} END{printf "%.2f %.2f %.2f %.2f", t, w, r, c}'; }
  over() { # over <label> <seconds>: percent of one core per process over that time
    local a b m
    mk
    a=$(cpus)
    sleep $2
    b=$(cpus)
    m=$(since | grep -oE 'mem=[0-9]+' | grep -oE '[0-9]+' | sort -n | tail -1)
    print "LOAD $n windows, $1: $(print $a $b | awk -v s=$2 '{printf "Chukki %.1f%% WindowServer %.1f%% replayd %.1f%% Chrome %.1f%%", ($5-$1)/s*100, ($6-$2)/s*100, ($7-$3)/s*100, ($8-$4)/s*100}'); memory $m MB; longest main-thread row $(slowmax) ms" | tee -a $RES
  }
  for k in ${=LOADS:-1 12 30 60}; do
    probe
    n=$(pv tiles)
    ((k > n)) && openmore $((k - n))
    probe
    n=$(pv tiles)
    url $PG 3
    s0
    goin
    sleep 4
    over "reading a still page" 20
    req "do=meter on" 0.5
    mk
    req "do=scroll 0 -8 8" 0.5
    over "scrolling it" 6
    sleep 2
    req "do=meter off" 0.3
    print "LOAD $n windows, scroll: $(meteravg canvas) of 120 on the glass" | tee -a $RES
    req "do=leave" 0.3
    mouse click view all
    sleep 4
    over "all windows in view, at rest" 20
    mouse move view empty
    mk
    req "do=pan 0 -8 6" 0.3
    over "moving the canvas" 5
    print "LOAD $n windows, canvas: ticks $(since | grep -oE 'ticks/s=[0-9]+' | grep -oE '[0-9]+' | sort -n | tail -4 | head -1) a second" | tee -a $RES
    sleep 1.5
  done
  pass load
}
# Stage Manager may stay on while the canvas is in full screen. Trial, no verdict on the app: on again with all
# windows of an app in one group (AppWindowGroupingBehavior 1), does a window of the hidden display you are not in
# stay live?
g_smfull() {
  local g0=$(defaults read com.apple.WindowManager GloballyEnabled) b0=$(defaults read com.apple.WindowManager AppWindowGroupingBehavior) one=$TW k b r
  sizes() { swift -e 'import CoreGraphics; for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [] where (w["kCGWindowOwnerName"] as? String) == "Google Chrome" && w["kCGWindowLayer"] as? Int == 0 { let b = w["kCGWindowBounds"] as! [String: CGFloat]; print("\(Int(b["Width"]!))x\(Int(b["Height"]!))", terminator: " ") }' 2>/dev/null; }
  url $PGA 4
  tw
  one=$TW
  openmore 2
  print -r -- "INFO SM windows=$(pv tiles)" | tee -a $RES
  { for k in "0 0" "1 1" "1 0"; do # off; on, all windows at once; on, one at a time
    b=(${=k})
    defaults write com.apple.WindowManager AppWindowGroupingBehavior -bool $([[ $b[2] == 1 ]] && print true || print false)
    defaults write com.apple.WindowManager GloballyEnabled -bool $([[ $b[1] == 1 ]] && print true || print false)
    sleep 8
    s0
    mouse click view all
    sleep 1.5
    mk
    sleep 4
    r=$(topfps $one)
    s0
    goin
    mk
    sleep 4
    print -r -- "INFO SM on=$b[1] together=$b[2]: the spinning window $one at ${r:-0}/s from the canvas, $(topfps $one)/s while in window $TW; sizes $(sizes)" | tee -a $RES
    shot sm$b[1]$b[2]
  done; } always {
    defaults write com.apple.WindowManager AppWindowGroupingBehavior -bool $([[ $b0 == 1 ]] && print true || print false)
    defaults write com.apple.WindowManager GloballyEnabled -bool $([[ $g0 == 1 ]] && print true || print false)
  }
  pass smfull
}
# nothing stays after a window closes, and round 8 is as fast as round 2: 4 windows opened, used and closed, 8 times
# over
g_p0leak() {
  local k id ids m a p th ws lt sl r
  local -i early=0 late=0
  local -a first last
  held() { top -l 1 -pid $1 -stats $2 | tail -1 | tr -d '+-' | tr -s ' '; }
  tst L01
  url $PG 4
  for k in {1..8}; do
    M=0
    mk
    openmore 4
    s0
    goin
    req "do=scroll 0 -8 1" 1.3
    req "do=leave" 0.3
    mouse click view all
    sleep 0.8
    r=$(lines)
    for id in 1 2 3; do
      req "do=go $JT" 1
      req "do=fingers tap4" 1
    done
    lt=$(tail -n +$((r + 1)) $LOG | grep -oE 'slow frames [0-9]+' | awk '{s+=$3} END{print s+0}')
    # 6 zooms: late frames, ms spent waiting for WindowServer
    sl=$(tail -n +$((r + 1)) $LOG | grep 'slow: commit' | awk '{s+=$4} END{printf "%d", s}')
    ids=()
    for id in $(grep -oE 'new: window [0-9]+ asked' $LOG | grep -oE '[0-9]+'); do [[ $id == $TW ]] || grep -q "closed: window $id\b" $LOG || ids+=($id); done
    for id in $ids; do
      req "do=close $id" 0
      waitfor "closed: window $id" 5
    done
    sleep 4
    probe
    m=$(pv mem)
    a=$(pv alive)
    read p th <<<"$(held $(pgrep -x Chukki | head -1) ports,threads)"
    ws=$(held $(pgrep -x WindowServer) mem,ports)
    print "INFO L01 round $k: ${#ids} closed, tiles=$(pv tiles) alive=$a mem=$m MB ports=$p threads=$th; 6 zooms, $lt late frames, $sl ms of waits; WindowServer $ws" | tee -a $O/results.txt
    ((k == 2)) && first=("$m" "$p")
    last=("$m" "$p")
    ((k > 1 && k < 5)) && ((early += lt))
    ((k > 5)) && ((late += lt))
    chk "round $k: $(tail -n +$((r + 1)) $LOG | grep -c 'flight: ') zooms, not 6" same "$(tail -n +$((r + 1)) $LOG | grep -c 'flight: ')" 6
    chk "round $k: no numbers" test -n "$m" -a -n "$p"
    chk "round $k: ${#ids} windows closed, not 4" same "${#ids}" 4
    chk "round $k: alive=$a with tiles=$(pv tiles)" same "$a" "$(pv tiles)"
  done
  chk "memory grew from $first[1] MB after round 2 to $last[1] MB after round 8" ge $((first[1] + 15)) $last[1]
  chk "ports grew from $first[2] to $last[2]" ge $((first[2] + 40)) $last[2]
  chk "slower: $early late frames in rounds 2 to 4, $late in 6 to 8" ge $((early + 5)) $late
  ok
}
# 40 windows closed at once: 56 at once left 22 failed captures, 9 pipes each in macOS's capture service (256 at
# most, then no app can capture)
g_p0burst() {
  local f0 f n b
  fds() { lsof -p $(pgrep -x replayd) 2>/dev/null | wc -l | tr -d ' '; }
  openmore 39
  tst L02
  req "do=leave" 0.3
  mouse click view all
  sleep 2
  f0=$(fds)
  probe
  n=$(pv own | tr ',' '\n' | grep -c .)
  mk
  req "do=close" 0
  for b in {1..60}; do
    (($(since | grep -oE 'closed: window [0-9]+ "' | sort -u | wc -l) >= n)) && break
    sleep 0.5
  done
  sleep 4
  f=$(fds)
  print "INFO L02 $n windows closed at once: $(since | grep -c 'capture stopped') captures lost their window, $(since | grep -c 'is on no screen') new ones not asked for, $(since | grep -c 'capture error') failed; open files $f0 before, $f after" | tee -a $RES
  chk "no capture lost its window: nothing was tested" ge "$(since | grep -c 'capture stopped')" 1
  chk "a capture was started for a window that had gone" hasnt "capture error"
  chk "a closed window came back" hasnt "Chrome asks first"
  chk "the capture service kept $((f - f0)) more open files" ge 8 $((f - f0))
  ok
}
# Stage Manager on at the launch, a click into a window before the 6 s look: the app came back to the front and the
# window lost the keyboard
g_p0launch() {
  tst L03
  chk "Stage Manager was not on at the launch: nothing was tested" grep -q "Stage Manager: was on" $LOG
  mk
  mouse click tile 0.5 0.5
  waitfor "in: window $TW" 3
  chk "the click came after the 6 s look: nothing was tested" ge 5.8 "$(since | grep -m1 "in: window $TW" | grep -oE '^[0-9.]+')"
  sleep 4
  probe
  chk "the app took the front back after the click" test -z "$(since | sed -n "/ in: window $TW/,\$p" | grep 'launch: lost the front')"
  chk "the window did not take the keyboard" hasnt "did not take the keyboard"
  chk "you are not in it: $(pv inside)" same "$(pv inside)" "$TW"
  ok
}
# Stage Manager turned on while the app runs takes the windows away. The toast says so and its button turns it off;
# the window is sharp and yours again
g_smcame() {
  tst B41
  local g0=$(defaults read com.apple.WindowManager GloballyEnabled)
  {
    mk
    defaults write com.apple.WindowManager GloballyEnabled -bool true
    waitfor "toast: Stage Manager is on" 4
    chk "no toast" has "toast: Stage Manager is on"
    sleep 12
    shot b41
    mk
    press 36
    waitfor "Stage Manager: turned off" 4
    chk "the toast was gone after 12 s, or its button did nothing" has "Stage Manager: turned off"
    chk "still on" same "$(defaults read com.apple.WindowManager GloballyEnabled)" 0
    sleep 7
    mk
    mouse click tile 0.5 0.5
    waitfor "in: window $TW" 4
    sleep 3
    chk "the click did not go in" has "in: window $TW"
    chk "thrown out again" hasnt "why=other app|did not take the keyboard"
    chk "blurry" hasnt "blurry: window $TW"
    ok
  } always { defaults write com.apple.WindowManager GloballyEnabled -bool $([[ $g0 == 1 ]] && print true || print false); }
}
g_omni() {
  omnirow B44 100
  omnirow B50 72
}           # B50: at 72% the open list drew the page 1.4% smaller
omnirow() { # Clicks on the address bar at the window's top
  local i w h y v0 p0 o b=${1:l}
  openmore 1
  tst $1
  req "do=go $JT" 1.2
  [[ $2 == 100 ]] || {
    zoom $2
    clickin 0.5 0.5
  }
  mk
  probe
  read -r w h <<<"${$(pv size)/x/ }"
  y=$((18.0 / h))
  v0=$(pv view)
  p0=$(pv px)
  o=$(cnt "out: window $TW why=edge")
  for i in {1..8}; do
    mouse click tile 0.5 $y
    sleep 0.25
    ((i > 4)) && {
      press 5
      press 31
      press 31
      sleep 0.5
    } # clicks 5 to 8 type "goo": Chrome's suggestion list made a picture part of the stage
    ((i == 4 || i == 5)) && shot $b-$i
    probe
    print "$1 $i open view=$(pv view) px=$(pv px) wide=$(pv wide) popups=$(pv popups) zoom=$(pv zoom) wshift=$(pv wshift) pshift=$(pv pshift)" >>$O/$b.txt
    [[ $(pv wide) == true && $(pv pshift) != $(pv wshift) ]] && WHY=${WHY:-"click $i: the picture is the stage at $(pv pshift) from the place, the window at $(pv wshift)"}
    [[ $(pv view) == $v0 ]] || WHY=${WHY:-"the window moved on click $i: $(pv view), was $v0"}
    [[ $(pv px) == $p0 ]] || WHY=${WHY:-"the picture changed size on click $i: $(pv px), was $p0"}
    press 53
    ((i > 4)) && press 53
    sleep 0.6
    probe
    print "$1 $i shut view=$(pv view) px=$(pv px) wide=$(pv wide)" >>$O/$b.txt
    [[ $(pv view) == $v0 && $(pv px) == $p0 ]] || WHY=${WHY:-"after Esc $i: view $(pv view) px $(pv px), was $v0 $p0"}
  done
  chk "the pointer went out at the window's edge: $(($(cnt "out: window $TW why=edge") - o)) times" same "$(cnt "out: window $TW why=edge")" "$o"
  # at 72%: the window's own picture held the list too, drawn 1.4% smaller (Tile.markPart): each such picture has
  # the window's part found
  chk "no picture held the list: the list did not open" has "frame: window $TW holds its small windows"
  chk "a picture with the list had no part of the window" hasnt "frame: window $TW holds its small windows.*not found"
  chk "a stretched picture showed: the stage's picture came late" hasnt "frame: window $TW no picture of the stage"
  # why=edge: the test's first click goes in, out "off the stage" and in again (its points are on your screen
  # until the pointer is in)
  ok
}
# A page with 4 lists and a card that drags as Trello's do (HTML5 drag and drop)
DND="data:text/html;base64,PHRpdGxlPmRuZDwvdGl0bGU+PHN0eWxlPmJvZHl7bWFyZ2luOjA7ZGlzcGxheTpmbGV4O2hlaWdodDoxMDB2aDtmb250OjIwcHggc2Fucy1zZXJpZjt1c2VyLXNlbGVjdDpub25lfS5se2ZsZXg6MTttYXJnaW46OHB4O2JhY2tncm91bmQ6I2RkZH0uY3toZWlnaHQ6ODBweDttYXJnaW46OHB4O2JhY2tncm91bmQ6IzQ4Yztjb2xvcjojZmZmfTwvc3R5bGU+PGRpdiBjbGFzcz1sIGlkPUwxPjxkaXYgY2xhc3M9YyBpZD1DIGRyYWdnYWJsZT10cnVlPmNhcmQ8L2Rpdj48L2Rpdj48ZGl2IGNsYXNzPWwgaWQ9TDI+PC9kaXY+PGRpdiBjbGFzcz1sIGlkPUwzPjwvZGl2PjxkaXYgY2xhc3M9bCBpZD1MND48L2Rpdj48c2NyaXB0PmxldCBuPTAsbXY9MCx0MD0nJztkb2N1bWVudC5vbm1vdXNlZG93bj1lPT57ZG9jdW1lbnQudGl0bGU9J2Rvd24nO3QwPWUudGFyZ2V0LmlkKydfJytlLmNsaWVudFgrJ18nK2UuY2xpZW50WX07ZG9jdW1lbnQub25tb3VzZW1vdmU9ZT0+e2lmKGUuYnV0dG9ucyltdisrfTtkb2N1bWVudC5vbm1vdXNldXA9KCk9PntpZihkb2N1bWVudC50aXRsZT09J2Rvd24nKWRvY3VtZW50LnRpdGxlPSd1cF9tb3Zlcz0nK212KydfYXRfJyt0MH07ZG9jdW1lbnQucXVlcnlTZWxlY3RvckFsbCgnLmwnKS5mb3JFYWNoKGw9PntsLm9uZHJhZ292ZXI9ZT0+e2UucHJldmVudERlZmF1bHQoKTtuKyt9O2wub25kcm9wPWU9PntlLnByZXZlbnREZWZhdWx0KCk7bC5hcHBlbmRDaGlsZChDKTtkb2N1bWVudC50aXRsZT0nZHJvcD0nK2wuaWQrJ19vdmVyPScrbn19KTtDLm9uZHJhZ3N0YXJ0PWU9PntlLmRhdGFUcmFuc2Zlci5zZXREYXRhKCd0ZXh0JywneCcpO2RvY3VtZW50LnRpdGxlPSdkcmFnJ307Qy5vbmRyYWdlbmQ9ZT0+e2lmKCFkb2N1bWVudC50aXRsZS5zdGFydHNXaXRoKCdkcm9wJykpZG9jdW1lbnQudGl0bGU9J2VuZD0nK2UuZGF0YVRyYW5zZmVyLmRyb3BFZmZlY3QrJ19vdmVyPScrbn08L3NjcmlwdD4="
starts() { [[ $1 == $2* ]]; }
dragrow() { # $1 row, $2 zoom: the card from list 1 out past the window's right edge and back to list 3, then let go
  url "$DND" 4
  tst $1
  req "do=leave" 0.2
  zoom $2
  clickin 0.9 0.9
  probe
  mk
  MW=2.5 mouse drag tile 0.12 0.12 1.05 0.5 0.62 0.4
  sleep 1
  probe
  print "$1 zoom $2: title=$(ptitle) view=$(pv view) inside=$(pv inside) $(since | grep -cE 'out: window') outs, $(since | grep -cE 'pointer: ') pointer rows" >>$O/drag.txt
  since | grep -E "out: |in: |pointer: |do: mouse" >>$O/drag.txt
  chk "the card did not land in list 3: $(ptitle)" starts "$(ptitle)" "drop=L3"
  chk "the pointer went out during the drag" hasnt "out: window $TW"
  ok
}
# 8 lists of 380 pt: wider than the window, as a Trello board
BOARD="data:text/html;base64,PHRpdGxlPmJvYXJkPC90aXRsZT48c3R5bGU+Ym9keXttYXJnaW46MDtmb250OjIwcHggc2Fucy1zZXJpZjt1c2VyLXNlbGVjdDpub25lfSNCe2Rpc3BsYXk6ZmxleDtvdmVyZmxvdy14OmF1dG87aGVpZ2h0OjEwMHZofS5se2ZsZXg6MCAwIDM4MHB4O21hcmdpbjo4cHg7YmFja2dyb3VuZDojZGRkfS5je2hlaWdodDo4MHB4O21hcmdpbjo4cHg7YmFja2dyb3VuZDojNDhjO2NvbG9yOiNmZmZ9PC9zdHlsZT48ZGl2IGlkPUI+PGRpdiBjbGFzcz1sIGlkPUwxPjxkaXYgY2xhc3M9YyBpZD1DIGRyYWdnYWJsZT10cnVlPmNhcmQ8L2Rpdj48L2Rpdj48ZGl2IGNsYXNzPWwgaWQ9TDI+PC9kaXY+PGRpdiBjbGFzcz1sIGlkPUwzPjwvZGl2PjxkaXYgY2xhc3M9bCBpZD1MND48L2Rpdj48ZGl2IGNsYXNzPWwgaWQ9TDU+PC9kaXY+PGRpdiBjbGFzcz1sIGlkPUw2PjwvZGl2PjxkaXYgY2xhc3M9bCBpZD1MNz48L2Rpdj48ZGl2IGNsYXNzPWwgaWQ9TDg+PC9kaXY+PC9kaXY+PHNjcmlwdD5sZXQgbj0wLGx4PTAsbHk9MCxsdj0wO2RvY3VtZW50LmFkZEV2ZW50TGlzdGVuZXIoJ2RyYWdvdmVyJyxlPT57bisrO2x4PWUuY2xpZW50WDtseT1lLmNsaWVudFk7aWYoZS5jbGllbnRYPmlubmVyV2lkdGgtMTAwKUIuc2Nyb2xsTGVmdCs9MTU7aWYoZS5jbGllbnRYPDEwMClCLnNjcm9sbExlZnQtPTE1fSk7ZG9jdW1lbnQuYWRkRXZlbnRMaXN0ZW5lcignZHJhZ2xlYXZlJyxlPT57bHYrK30pO2RvY3VtZW50LnF1ZXJ5U2VsZWN0b3JBbGwoJy5sJykuZm9yRWFjaChsPT57bC5vbmRyYWdvdmVyPWU9PntlLnByZXZlbnREZWZhdWx0KCk7bisrfTtsLm9uZHJvcD1lPT57ZS5wcmV2ZW50RGVmYXVsdCgpO2wuYXBwZW5kQ2hpbGQoQyk7ZG9jdW1lbnQudGl0bGU9J2Ryb3A9JytsLmlkKydfc2Nyb2xsPScrTWF0aC5yb3VuZChCLnNjcm9sbExlZnQpfX0pO0Mub25kcmFnc3RhcnQ9ZT0+e2UuZGF0YVRyYW5zZmVyLnNldERhdGEoJ3RleHQnLCd4Jyk7ZG9jdW1lbnQudGl0bGU9J2RyYWcnfTtDLm9uZHJhZ2VuZD1lPT57aWYoIWRvY3VtZW50LnRpdGxlLnN0YXJ0c1dpdGgoJ2Ryb3AnKSlkb2N1bWVudC50aXRsZT0nZW5kPScrZS5kYXRhVHJhbnNmZXIuZHJvcEVmZmVjdCsnX3Njcm9sbD0nK01hdGgucm91bmQoQi5zY3JvbGxMZWZ0KSsnX292ZXI9JytuKydfbGFzdD0nK2x4KycsJytseSsnX2xlYXZlcz0nK2x2KydfZW5kYXQ9JytlLmNsaWVudFgrJywnK2UuY2xpZW50WX08L3NjcmlwdD4="
# $1 row, $2 zoom, $3 where the hand holds (1.05: 19 points past the window's edge): the card to the window's right
# edge, held there (the page scrolls the board, as Trello's does), back into the window, let go
edgerow() {
  url "$BOARD" 4
  tst $1
  req "do=leave" 0.2
  zoom $2
  clickin 0.9 0.9
  probe
  mk
  local h=${3:-1.05}
  MW=4 mouse drag tile 0.12 0.12 0.99 0.5 $h 0.5 $h 0.5 $h 0.5 $h 0.5 0.55 0.4
  sleep 1
  probe
  print "$1 zoom $2: title=$(ptitle) view=$(pv view) inside=$(pv inside) $(since | grep -cE 'out: window') outs" >>$O/drag.txt
  since | grep -E "out: |in: |pointer: |do: mouse|warp" >>$O/drag.txt
  chk "the card did not land in a list: $(ptitle)" starts "$(ptitle)" "drop=L"
  chk "the board did not scroll: $(ptitle)" hasnt_ "$(ptitle)" "scroll=0"
  chk "the pointer went out during the drag" hasnt "out: window $TW"
  ok
}
hasnt_() { [[ $1 != *$2* ]]; }
# B49: the card held with one finger while two scroll the board: 3 moving fingers in the middle of the drag (out
# why=fingers, 7 jumps back)
fingerrow() {
  url "$DND" 4
  tst B49
  s0
  clickin 0.9 0.9
  probe
  mk
  MW=0.5 mouse drag tile 0.12 0.12 0.4 0.5 0.62 0.4
  req "do=fingers 3 3" 1.5
  probe
  print "B49: title=$(ptitle) inside=$(pv inside)" >>$O/drag.txt
  since | grep -E "out: |touch: |fingers|pointer: " >>$O/drag.txt
  chk "the card did not land in list 3: $(ptitle)" starts "$(ptitle)" "drop=L3"
  chk "the pointer went out during the drag" hasnt "out: window $TW"
  ok
}
g_drag() {
  dragrow B45 100
  dragrow B46 44
  edgerow B47 100
  edgerow B48 44
  fingerrow
}
# diagnosis, not in ORDER: WindowServer's CPU per state, with a page that repaints all of itself every frame
WSP='data:text/html,<title>wsload</title><style>@keyframes%20m{to{background-position:400%25%200}}</style><body%20style="margin:0;height:100vh;background:linear-gradient(90deg,%23246,%23c84,%23264,%23a26,%23246);background-size:400%25%20100%25;animation:m%202s%20linear%20infinite">'
wsc() { print "WS $1 $(top -l 7 -s 1 -stats command,cpu -o cpu -n 20 | awk '/^WindowServer/ {print $2}' | tail -5 | tr '\n' ' ')| app $(top -l 2 -s 1 -stats command,cpu -n 40 | awk '/^Chukki/ {print $2}' | tail -1) | $(since | grep -oE 'top=window [0-9]+ at [0-9]+/s, asked [0-9]+' | tail -1)" >>$O/ws.txt; }
g_wsload() {
  url "$WSP" 4
  tst W90
  req "do=go $JT" 1.5
  mouse move tile 0.5 0.5
  sleep 1
  wsc in-window-100
  s0
  sleep 1
  wsc out-100
  zoom 60
  sleep 1
  wsc zoom-60
  zoom 20
  sleep 1
  wsc zoom-20
  ok
}
# with the keyboard the ring is the colour, without it the edge is, with no colour the ring is the accent again
g_colour() {
  local o c r
  openmore 1
  o=$(others | head -1)
  s0
  zoom 60
  tst B42
  req "do=go $JT" 1.2
  s0
  zoom 60
  probe
  r=$(pv ring)
  req "do=colour $JT purple" 0.5
  probe
  c=${$(pv ring)%%/*}
  shot b42-focus
  chk "the ring kept its colour: $(pv ring)" diff_ "$c" "${r%%/*}"
  chk "the ring is not 3 points: $(pv ring)" same "$(pv ring)" "$c/1.000/3.000"
  chk "two lines: the edge shows beside the ring, $(pv edge)" same "$(pv edge)" "$c/0.000/2.000"
  req "do=go $o" 1.2
  s0
  zoom 60
  probe
  shot b42-rest
  chk "at rest the edge is not the colour: $(pv edge)" same "$(pv edge)" "$c/1.000/2.000"
  chk "the other window's ring is not the accent: $(pv ring)" same "$(pv ring)" "$r"
  req "do=select $JT" 0.5
  probe
  shot b42-picked
  chk "selected: its line is not the colour: $(pv mark), edge $(pv edge)" same "$(pv mark) $(pv edge)" "$c/1.000/3.000 $c/0.000/2.000"
  req "do=select" 0.5
  req "do=go $JT" 1.2
  probe
  shot b42-in
  chk "in the window at 100% a line shows around it: ring $(pv ring), edge $(pv edge)" same "$(pv ring) ${${$(pv edge)#*/}%/*}" "none 0.000"
  req "do=colour $JT none" 0.5
  zoom 60
  probe
  chk "None left a coloured ring: $(pv ring)" same "$(pv ring)" "$r"
  ok
  tst B43
  req "do=go $JT" 1.2
  mouse move view mapblock
  sleep 0.5
  probe
  shot b43-map
  read -r g1 g2 g3 g4 <<<"${$(pv mapring)//\// }"
  chk "the map ring is off the edge of the block you are in: $(pv mapring)" same "$g1 $g2 $g3 $g4" "0.0 0.0 0.0 0.0"
  chk "a white line inside the ring: $(pv mapline)" same "$(pv mapline)" "0.0"
  ok
}
g_switch() { # 12 quick switches, the click soon after the overview lands
  local i n l h
  openmore 3
  s0
  tst L04
  req "theme=Graphite" 0.5
  mouse click tile 0.5 0.5
  sleep 1.5
  mk
  for i in {1..12}; do
    req "do=handreal 2.2" 0
    req "do=fingers tap4" 0.55
    MW=0.05 mouse move tile 0.5 0.5
    req "do=fingers tap4" 0
    sleep 1.8
    # the move after the way out lands (505 ms): the hook asks the window server for its window list on the main
    # thread (9 to 11 ms), a late landing frame a hand never makes. In goes with the tap on the window under the
    # pointer, since a click zooms no more (F02)
  done
  n=$(since | grep -c "flight: ")
  l=$(since | grep "flight: " | grep -vc "slow frames 0")
  bm "quick switches" "$n zooms, $l with a late frame, $(since | grep 'flight: ' | grep -oE 'slow frames [0-9]+' | awk '{s+=$3} END{print s+0}') late frames; way in $(since | grep -oE 'slow: way in [0-9.]+' | awk '{print $4}' | sort -n | tail -1) ms at worst; passes over 6 ms: $(since | grep -c 'pass: ')"
  h=$(since | grep -oE 'longest still [0-9]+' | awk '{print $3}' | sort -n | tail -1)
  bm "pointer in a switch" "stood still for $h ms at worst ($(since | grep -oE 'longest still [0-9]+' | awk '{print $3}' | sort -n | tr '\n' ' '))"
  chk "the pointer stood still for $h ms" le "$h" 50
  chk "only $n zooms" ge "$n" 20
  chk "the pointer you see jumped in a window" hasnt "largest step ([4-9][0-9][0-9]|[0-9]{4}) pt in the window"
  chk "$l of $n zooms had a late frame" le "$l" 6
  ok # runs of the fix: 2 to 5 zooms with a late frame, 8 once (12-17); before it 24 of 24. One late frame each
}
# diagnosis, not in ORDER: how long macOS holds the hand after a pointer jump, in front and with Chrome in front
g_hold() {
  s0
  mk
  req "do=holdtest" 0
  waitfor "holdtest done" 40
  since | grep "do: holdtest" | sed 's/^/INFO canvas in front: /' | tee -a $O/results.txt
  s0
  goin
  mk
  req "do=holdtest" 0
  waitfor "holdtest done" 40
  since | grep "do: holdtest" | sed 's/^/INFO Chrome in front: /' | tee -a $O/results.txt
  pass hold
}
row_y08() {
  tst Y08
  url $ASK 3
  s0
  goin
  req "do=click 0.5 0.5" 1.5
  mk
  req "do=close" 0
  waitfor "Chrome asks first" 6
  chk "no Chrome asks row" has "Chrome asks first"
  goin
  req "do=key 36" 2
  ok # Leave: the window goes
}
g_y08() { row_y08; }
g_p0many() { # thirteen tiles or more (N13), opened by do=open only
  probe
  n=$(since | grep -oE "tiles=[0-9]+" | tail -1 | cut -d= -f2)
  k=$((13 - ${n:-1}))
  ((k > 10)) && k=10
  ((k > 0)) && openmore $k
  tst R23
  s0
  zoom 30
  req "do=leave" 0.2
  mouse move view empty
  mk
  req "do=pan 0 -8 3" 3.5
  chk "pan row K over 5% of M" panok
  ok
}

# the whole stage shown in tiles, a stretched picture, address-bar flicker while numbers count. One minute: pictures
# to look at, no long rows
g_quick() {
  tst Q01
  s0
  zoom 20
  req "do=leave" 0.2
  mouse move view empty
  sleep 2
  shot q01-overview
  ok # LOOK q01-overview: each tile the window alone, no stage menu bar, no dark floor around it
  tst Q02
  s0
  goin
  sleep 1
  local k
  for k in 1 2 3 4 5 6; do
    shot q02-count-$k
    sleep 0.15
  done
  ok # LOOK q02-count-*: the counting page, address bar the same in all six
  tst Q03
  mouse right tile 0.5 0.5
  sleep 1
  shot q03-menu
  press 53
  sleep 0.5
  ok # LOOK q03-menu: the menu over the page, the tile the same size
  tst Q04
  infocus
  sleep 1.5
  shot q04-focus
  ok # LOOK q04-focus: the window fills the screen, no stage menu bar
  tst Q05
  s0
  zoom 20
  sleep 3
  bm "WindowServer open, 4 windows" "$(top -l 1 -pid $(pgrep -x WindowServer) -stats mem | tail -1)"
  footprint -p $(pgrep -x Chukki) >$O/q05-footprint.txt 2>&1
  ok # Limit 1.8 GB, closed about 1.0 to 1.1 GB
  tst Q06
  url $PG 3
  infocus
  req "do=meter on" 0
  mk
  req "do=scroll 0 -8 4" 5
  bm "WindowServer in focus, scrolling" "$(top -l 1 -pid $(pgrep -x WindowServer) -stats mem | tail -1)"
  req "do=meter off" 0.5
  chk "fewer than 3 meter rows of 110" ge "$(meterok 110 2)" 3
  bm "scroll in focus" "$(meteravg canvas) of 120 on the glass"
  ok # the focus picture pool (queueDepth) in memory, and its frame rate
}
# the stage has its full size from the start, one mode for good (a grown stage gave no pictures in its grown part);
# a page's picture-in-picture window leaves the stage (STRESS CH06)
g_p0stage() {
  tst S23
  # the launch only: rows before the test's own window
  local pre=$(awk '/do: open|new: window [0-9]+ (asked|sent)/{exit} {print}' $LOG)
  chk "the stage was laid out $(print -r -- $pre | grep -cE 'stage: [0-9]+x[0-9]+@') times at launch, not once" same "$(print -r -- $pre | grep -cE 'stage: [0-9]+x[0-9]+@')" 1
  chk "the stage grew at launch" eval "! print -r -- \$pre | grep -q 'stage: grew'"
  chk "a window was staged twice at launch" same "$(print -r -- $pre | grep -oE 'stage: window [0-9]+ is at place' | sort | uniq -d | wc -l | tr -d ' ')" 0
  ok # windows hid and showed at the first open
  tst S20
  M=0
  chk "the stage did not start at its full size" has "stage: [0-9]+x[0-9]+ points, ([4-9]|1[0-2]) places, "
  openmore 3
  probe
  M=0
  chk "no place to spare: $(pv places) places for $(pv tiles) windows" ge "$(pv places)" "$(($(pv tiles) + 1))"
  chk "the stage changed mode" hasnt "stage: grew"
  chk "the test window $TW is not in a far place (row 2 or later)" eval "since | grep -qE 'stage: window $TW is at place ([4-9]|1[01]) '"
  ok
  tst S21
  url $PG 4
  s0
  goin
  req "do=meter on" 1
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  chk "fewer than 3 meter rows of 114 in a far place" ge "$(meterok 114 2)" 3
  chk "an out row" hasnt "out: window"
  ok
  tst S22
  url "$PIP" 4
  s0
  goin
  mk
  mouse click tile 0.5 0.5
  waitfor "pip: floating window .* moved from the stage to your screen" 12
  shot s22
  sleep 1 # no pip row at all: the shot shows whether Chrome opened one
  probe
  chk "PiP did not open: $(ptitle)" eval "[[ '$(ptitle)' == *pipok* ]]"
  chk "the window did not leave the stage" has "pip: floating window .* moved from the stage to your screen"
  chk "the tile left" hasnt "out: window .*why=unknown"
  ok
}

# W: every other way out of the app leaves nothing behind
gone() {
  quitwait "quit: gone"
  chk "still running" eval "! running"
  chk "no 'streams stopped'" has "quit: [0-9]+ streams stopped"
  chk "a window without a home" hasnt "kept for the next quit"
  quitted $TW
}
g_qW1() {
  tst W01
  s0
  req "open=settings" 1.5
  mk
  req "do=press 12 cmd" 0
  gone
  ok
}
g_qW2() {
  tst W02
  s0
  req "do=customsize" 1.5
  shot w02
  mk
  req "do=press 12 cmd" 0
  gone
  ok
}
g_qW3() {
  tst W03
  local p0=$(pgrep -x Chukki)
  s0
  mk
  req "do=reopenapp" 0
  waitfor "quit: gone" 8
  sleep 6
  local p1=$(pgrep -x Chukki)
  chk "no new copy: was $p0, now $p1" eval "[[ -n '$p1' && '$p1' != '$p0' ]]"
  chk "more than one copy" eval "[[ $(pgrep -x Chukki | wc -l) -eq 1 ]]"
  quitted $TW
  ok
}

g_p0space() { # Y06: the new window is born while Chrome is front (NOTW=1: no test window yet)
  tst Y06
  activate com.google.Chrome
  sleep 1
  mk
  req 'do=open incognito' 0
  waitfor "new: window [0-9]+ asked" 15
  sleep 1
  probe
  TW=$(pv test)
  chk "a space row with no coming back row" y06ok
  chk "canvas not on screen in 1 s" same "$(pv space)" true
  ok
}

g_p0e2e() { # the app's own end-to-end run (--e2e)
  waitfor "E2E DONE" 150
  e2e() {
    tst $1
    M=0
    local x
    for x in $2 $3; do
      chk "E2E FAIL: $x" hasnt "E2E FAIL.*$x"
      chk "no E2E PASS row: $x" has "E2E PASS.*$x"
    done
    ok
  }
  M=0
  e2e K01 "A: typed text reaches" "pointer back on the canvas"
  e2e K02 "B: typed text reaches B" "the jump key gave"
  e2e M14 "C: File > New tab" "C: a window with 2 tabs"
}

# R20: the tile against the same window on your screen (native needs a window that is no full-screen Space)
g_p0windowed() {
  tst R20
  s0
  goin
  chk "the page did not load" url $PG 4
  s0
  goin
  req "do=meter on" 1
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  chk "the canvas side ran on a part of the stage" hasnt "capture: window $TW part of the stage"
  c=$(meteravg canvas)
  req "do=native on" 2
  req "do=scroll 0 -8 4" 5
  req "do=native off" 2
  n=$(meteravg native)
  chk "canvas $c new/s, native $n" ge "$c" "$(awk -v n=$n 'BEGIN{print n*0.95}')"
  chk "longest stretch over 2" ge "$(meterok 0 2)" 1
  ok
}

q_sigterm() { # $1 id, $2 why regex: quit, then the Spaces and Stage Manager as before
  chk "no quit row" has "quit: asked by $2"
  chk "no out of full screen row" has "quit: out of full screen in [0-9]+ ms"
  chk "out of full screen in $(numin 'out of full screen in [0-9]+') ms" le "$(numin 'out of full screen in [0-9]+')" 1500
  chk "full screen timed out" hasnt "timed out"
  chk "full-screen Spaces $(fsn), before launch $N0" same "$(fsn)" $N0
  [[ $SM0 == 1 ]] && chk "Stage Manager not back on" has "Stage Manager: back on"; return 0
}
g_qY01() {
  tst Y01
  mk
  pkill -TERM -x Chukki
  quitwait "quit: (out of full screen|full screen exit timed out)"
  q_sigterm Y01 SIGTERM
  quitted $TW
  ok
  tst Y04
  /bin/cp -f $LOG $O/Y01.log
  /bin/rm -f $LOG
  M=0
  open -n $APP --args --hooks
  chk "no launch row" waitfor "launch: [0-9]+ placeholders at their saved places" 12
  sleep 8
  chk "full-screen Spaces $(fsn), not one more than $N0" same "$(fsn)" $((N0 + 1))
  local id
  for id in $LEFT; do
    req "do=close $id" 0
    waitfor "closed: window $id" 4
  done
  LEFT=()
  ok
}
# The app is killed with no word: Stage Manager comes back by itself
g_qX32() {
  tst X32
  chk "Stage Manager was off before this run" same "$(defaults read $DOM stageManagerWasOn 2>/dev/null)" 1
  chk "still on while the app runs" same "$(defaults read com.apple.WindowManager GloballyEnabled)" 0
  pkill -KILL -f "$APP/Contents/MacOS/Chukki"
  sleep 3
  chk "Stage Manager did not come back" same "$(defaults read com.apple.WindowManager GloballyEnabled)" 1
  chk "the note is still there" test -z "$(defaults read $DOM stageManagerWasOn 2>/dev/null)"
  quitted $TW
  ok
}
g_qY02() {
  tst Y02
  s0
  mouse click view empty
  sleep 0.4
  probe
  chk "this app not front: $(pv front)" same "$(pv front)" Chukki
  mk
  press 12 cmd
  quitwait "quit: (out of full screen|full screen exit timed out)"
  q_sigterm Y02 "the key q"
  chk "streams not stopped" has "quit: [0-9]+ streams stopped"
  quitted $TW
  ok
} # C7: the quit stop
g_qY03() {
  tst Y03
  s0
  goin
  req "do=click 0.986 0.052" 0.8
  mk
  pkill -TERM -x Chukki
  quitwait "quit: (out of full screen|full screen exit timed out)"
  q_sigterm Y03 SIGTERM
  chk "pointer not on your screen" same "$(ptr)" main
  chk "a Chrome menu on screen" has_nomenu
  quitted $TW
  ok
}
has_nomenu() { [[ $(info) == *chrome_menus=0* ]]; }
g_qY05() { # Command-Q with the keyboard in a window quits Chukki, and Chrome stays
  tst Y05
  s0
  goin
  mk
  press 12 cmd
  quitwait "quit: (out of full screen|full screen exit timed out)"
  q_sigterm Y05 "the key q in window $TW"
  chk "no row for Command-Q in the window" has "keys: command-Q in window $TW"
  chk "Chukki still runs" same "$(pgrep -x Chukki | wc -l | tr -d ' ')" 0
  chk "Chrome quit with it" ge "$(pgrep -x 'Google Chrome' | wc -l | tr -d ' ')" 1
  /bin/cp -f $LOG $O/Y05.log
  quitted $TW
  NOTW=1
  start --hooks
  ok # the start closes the test window the quit left open
}
g_qX27() { # NOTW=1: quit at 0.5 s, while the full-screen entry runs
  tst X27
  quitapp
  /bin/rm -f $LOG
  M=0
  open -n $APP --args --hooks
  sleep 0.5
  pkill -TERM -x Chukki
  quitwait "quit: asked by"
  chk "no quit row" has "quit: asked by"
  chk "full-screen Spaces $(fsn), before $N0" same "$(fsn)" $N0
  /bin/cp -f $LOG $O/$G.log
  ok
}
g_qX28() {
  tst X28
  mk
  osascript -e 'quit app "Chukki"'
  quitwait "quit: (out of full screen|full screen exit timed out)"
  q_sigterm X28 "a quit request from"
  quitted $TW
  ok
}
g_qX29() {
  tst X29
  url $YT 10
  s0
  goin
  wr "do=key 3" "space: changed" 6 0.5
  mk
  pkill -TERM -x Chukki
  quitwait "quit: (out of full screen|full screen exit timed out)"
  q_sigterm X29 SIGTERM
  quitted $TW
  ok
}
g_qX30() {
  tst X30
  s0
  mouse click view size
  sleep 0.6
  for k in 1 2 3 4 5; do press 125; done
  press 36
  sleep 0.8
  probe
  chk "no alert" ge "$(pv windows)" 1
  mk
  pkill -TERM -x Chukki
  quitwait "quit: asked by"
  chk "no quit row" has "quit: asked by"
  chk "full-screen Spaces $(fsn), before $N0" same "$(fsn)" $N0
  quitted $TW
  ok
}

# ======================= P1 and P2 =======================

g_p1canvas() { # e2e-page.html
  url $EP 4
  tst X02
  s0
  zoom 100 bl
  req "do=leave" 0.3
  wr "do=toast hello" "do: toast shown" 3 0.4
  mk
  mouse click view toast
  sleep 0.8
  chk "toast click went in" hasnt "in: window"
  wr "do=coach" "do: coach, the line again" 3 0.4
  mk
  mouse click view coach
  sleep 0.8
  chk "coach click went in" hasnt "in: window"
  ok
  tst F17
  s0
  req "open=settings" 1.5
  zoom 70
  clickin
  probe
  c0=$(page clicks)
  read sx sy sw sh <<<"$(pv wframe | tr ',' ' ')"
  mk
  mouse move screen $(calc ${sx:-0} + ${sw:-0} / 2) $(calc ${sy:-0} + 60)
  sleep 0.6
  probe
  chk "no out row" has "out: window $TW"
  chk "the page got a click" same "$(page clicks)" "$c0"
  shot f17
  ok
  tst F22
  s0
  goin
  mk
  press 49 cmd
  sleep 1
  shot f22
  chk "no keys row" has "keys: command-tab, command-space"
  chk "no out row" has "out: window $TW"
  open -a $APP
  sleep 2
  ok
  tst F23
  s0
  goin
  mk
  press 49 ctrl cmd
  sleep 1
  probe
  chk "a keys row" hasnt "keys: command-tab"
  chk "inside not W" same "$(pv inside)" $TW
  press 53
  ok
  tst F30
  s0
  goin
  probe
  v=$(pv view)
  mk
  MW=1 mouse drag tile 0.3 0.02 0.5 0.3
  probe
  chk "no at place row" has "stage: window $TW is at place"
  chk "tile moved on the canvas" same "$(pv view)" "$v"
  ok
  tst G12
  s0
  req "do=leave" 0.2
  mouse move view empty
  mk
  wr "do=pan 0 40 1 cmd" "do: pan done" 5 0.5
  probe
  chk "the pan did not run" has "do: pan done"
  chk "scale $(pv scale) past the limits" ge "$(pv scale)" 0.06
  chk "scale $(pv scale) past the limits" le "$(pv scale)" 1
  ok
  tst G13
  s0
  mk
  wr "do=pinch 6" "do: pinch done" 5 0.5
  probe
  chk "scale $(pv scale) over 1" le "$(pv scale)" 1
  wr "do=pinch 0.05" "do: pinch done" 5 0.5
  probe
  chk "scale $(pv scale) under 0.06" ge "$(pv scale)" 0.06
  chk "slow row of $(slowmax) ms" le "${$(slowmax):-0}" 8
  ok
  tst X06
  s0
  req "do=leave" 0.2
  mouse move view empty
  probe
  o=${$(pv offset)#*,}
  mk
  wr "do=pan 0 -3 0.2 line" "do: pan done" 4 0.3
  probe
  n=$(numin "do: pan done, [0-9]+ events")
  d=$(calc ${${$(pv offset)#*,}:-0} - ${o:-0})
  chk "offset moved $d, not 36 a step x $n" near "${d#-}" "$(calc 36 \* ${n:-0})" 4
  chk "the pan did not run" ge "${n:-0}" 1
  ok
  tst X16
  url $DBL 3
  s0
  zoom 60
  mk
  mouse double tile 0.3 0.5
  sleep 1.2
  probe
  chk "title $(ptitle) not dbl" same "$(ptitle)" dbl
  ok
  tst X17
  s0
  zoom 60
  mk
  mouse right tile 0.5 0.5
  sleep 0.6
  chk "no menu on a right-click in the window" has "menu: window $TW, right-click"
  press 53
  ok
  tst X18
  url $EP 3
  s0
  goin
  mk
  MW=0.8 mouse drag tile 0.3 0.5 1.05 0.5
  chk "out row while held" hasnt "out: window"
  mk
  mouse move tile 1.06 0.5
  sleep 0.3
  probe
  chk "no out row in 50 ms of the move" within "do: mouse move tile 1.06" "out: window $TW" 50
  chk "pointer on the stage" same "$(pv onstage)" false
  ok
  tst X24
  s0
  activate com.apple.finder
  sleep 1
  open -a $APP
  sleep 1
  mk
  press 38 ctrl opt
  waitfor "modal: switcher open" 3
  chk "no switcher" has "modal: switcher open"
  req "do=switcher-close" 0.4
  ok
  tst S02
  s0
  zoom 60
  mk
  mouse click view focus
  sleep 1
  probe
  chk "focus not W" same "$(pv focus)" $TW
  ok
  tst S03
  s0
  zoom 60
  mk
  mouse click view title
  sleep 1
  probe
  chk "focus not W" same "$(pv focus)" $TW
  ok
  tst S05
  s0
  zoom 60
  for b in title close size centre; do
    mouse move view $b
    sleep 0.7
    shot s05-$b
  done
  ok
  tst S06
  s0
  zoom 60
  mouse move tile 0.5 0.5
  sleep 0.6
  shot s06
  ok
  tst S07
  s0
  zoom 60
  probe
  read x y w h <<<"$(vrect)"
  v=$(awk -v h=$h 'BEGIN{printf "%.4f", -14/h}')
  d=$(awk -v w=$w 'BEGIN{printf "%.4f", 0.3+200/w}')
  mk
  MW=1 mouse drag tile 0.3 $v $d $v
  wr "do=undo" "do: undo, " 3 0.3
  chk "no undo move row" has "do: undo, Undo Move done"
  mk
  MW=1 mouse drag tile 0.3 $v $d $v cmd
  wr "do=undo" "do: undo, " 3 0.3
  chk "no undo move row with cmd" has "do: undo, Undo Move done"
  ok
  tst S09
  s0
  mk
  req "do=colour $JT red" 0.6
  chk "no colour row" has "colour of window $TW .* is red"
  shot s09
  ok
  tst S10
  s0
  zoom 60
  req "do=paused $JT stale" 0.6
  mk
  mouse click view middle
  waitfor "paused: click on window $TW \(stale\)" 4
  chk "no paused click row" has "paused: click on window $TW \(stale\)"
  ok
  tst M11
  s0
  zoom 60
  mk
  mouse right view title
  sleep 0.6
  press 125
  press 36
  waitfor "rename: window $TW, field open" 3
  chk "no rename row" has "rename: window $TW, field open"
  press 53
  mk
  mouse right view title
  sleep 0.6
  press 125
  press 125
  press 124
  press 36
  waitfor "size: window $TW asked" 4
  chk "no size row" has "size: window $TW asked"
  ok
  tst Y09
  url $EP 3
  s0
  goin
  mk
  press 46 cmd
  waitfor "in: window $TW was minimized" 4
  chk "no minimized row" has "in: window $TW was minimized"
  mouse click view middle
  waitfor "paused: click on window $TW \(minimized\)" 5
  chk "no back from the Dock row" has "paused: click on window $TW \(minimized\)"
  ok
  tst Y13
  mk
  film Y13 "0 do=url $TWO" "1500 do=probe"
  sleep 0.5
  probe
  chk "title $(ptitle)" same "$(ptitle)" "test two"
  ok
  tst S04
  url $YT 8
  s0
  goin
  mk
  req "do=key 49" 0
  waitfor "media: window $TW (audio|quiet)" 8
  chk "no media row" has "media: window $TW (audio|quiet)"
  ok
  tst R25
  s0
  mk
  req "do=menuitem hide" 0
  waitfor "canvas: out of sight" 6
  open -a $APP
  waitfor "canvas: in sight" 6
  chk "no out of sight row" has "canvas: out of sight"
  chk "no in sight row" has "canvas: .*in sight"
  ok
  tst Y14
  s0
  mk
  req "do=menuitem hide" 0
  waitfor "canvas: out of sight" 5
  activate com.google.Chrome
  waitfor "front: Chrome has a workbench window, the canvas comes back" 5
  chk "no workbench row" has "front: Chrome has a workbench window, the canvas comes back"
  ok
  tst X25
  s0
  mk
  req "do=menuitem minimize" 1.5
  activate com.google.Chrome
  waitfor "front: Chrome has a workbench window, the canvas comes back" 5
  chk "no workbench row" has "front: Chrome has a workbench window, the canvas comes back"
  open -a $APP
  sleep 1
  ok
  tst X19
  url $PG 3
  s0
  goin
  press 17 cmd
  sleep 1
  mk
  MW=1.5 mouse drag tile 0.26 0.015 0.5 0.6
  waitfor "new: window [0-9]+ from Chrome" 5
  sleep 0.5
  chk "no new window from Chrome" has "new: window [0-9]+ from Chrome"
  shot x19
  ok
  tst X20
  url $POP 3
  s0
  goin
  mk
  req "do=click 0.5 0.5" 0
  waitfor "new: window [0-9]+" 5
  sleep 0.5
  probe
  o=$(pv offset)
  chk "no new window" has "new: window [0-9]+"
  req "do=scroll 0 -6 1" 1.5
  probe
  chk "offset moved" same "$(pv offset)" "$o"
  ok
  row_y08
  tst S01
  url $PG 3
  s0
  zoom 60
  probe
  read x y w h <<<"$(vrect)"
  mk
  MW=1 mouse drag view close $(fx $(calc $x + $w - 38)) $(fy $(calc $y - 14))
  chk "a drag off the mark closed W" hasnt "close: window $TW"
  mk
  mouse click view close
  waitfor "closed: window $TW, Chrome said so" 4
  chk "no close row" has "close: window $TW, Chrome's close button"
  chk "not closed in 300 ms" within "close: window $TW" "closed: window $TW" 300
  sleep 3.2
  chk "ghost tile" hasnt "Chrome asks first"
  TW=
  ok # C7: BREAK-IT 10
}

g_p1break() { # Rows for its fixes that real input can reach
  # B13 (BREAK-IT 13), first: a Dock window over the canvas after B03's Finder refused the drag. A hot key during
  # a tile drag is not taken.
  tst B13
  s0
  zoom 60
  probe
  read x y w h <<<"$(vrect)"
  v=$(awk -v h=$h 'BEGIN{printf "%.4f", -14/h}')
  d=$(awk -v w=$w 'BEGIN{printf "%.4f", 0.3+200/w}')
  mk
  film B13 "0 do=mouse drag tile 0.3 $v $d $v" "200 do=press 5 ctrl opt" "900 do=probe"
  # one film: the press lands inside the 480 ms drag (review)
  if has "do: mouse drag .* refused"; then WHY="B13 not tested: the drag was refused"; else chk "hot key taken mid-drag" has "during a drag, not taken"; fi
  has "arrange: " && wr "do=undo" "do: undo, " 3 0.3
  wr "do=undo" "do: undo, " 3 0.3
  ok # the arrange if it ran, then the move
  # B01 (BREAK-IT 1): the canvas on another Space and Chrome brought to the front: the canvas comes back, keys
  # never go to a window nobody sees.
  tst B01
  s0
  goin
  mk
  press 123 ctrl
  sleep 1.5
  probe # activating Finder (no window) never left the canvas Space; Control-Left does
  if [[ $(pv space) == false ]]; then
    activate com.google.Chrome
    waitfor "front: Chrome has a workbench window, the canvas comes back" 5
    sleep 1
    probe
    chk "no workbench row" has "front: Chrome has a workbench window, the canvas comes back"
    chk "canvas not on screen with Chrome in front" same "$(pv space)" true
  else WHY="B01 not tested: the canvas stayed on screen"; fi
  ok # C7: a pass that tested nothing is no pass
  # B03 (BREAK-IT 5): a Chrome window that opens while another app is in front joins with no flight and the other
  # app keeps the front.
  tst B03
  url "$POPL" 3
  s0
  clickin
  mk
  activate com.apple.finder
  waitfor "joined while .* is in front" 8
  sleep 1 # C7: the test's own incognito window, never your profile (R14)
  local j=$(since | grep -oE 'new: window [0-9]+ (from Chrome|asked)|window [0-9]+ joined while' | tail -1 | grep -oE '[0-9]+')
  if hasnt "joined while" && has "front: Google Chrome"; then WHY="B03 not tested: Chrome took the front itself"; else chk "no joined row" has "joined while .* is in front"; fi
  chk "front is not Finder: $(swift -e 'import AppKit; print(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")' 2>/dev/null)" same "$(swift -e 'import AppKit; print(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")' 2>/dev/null)" com.apple.finder
  if [[ -n $j ]]; then
    defaults write $DOM hookWindows -array-add -integer $j
    req "do=close $j" 0
    waitfor "closed: window $j" 4
  fi
  activate com.google.Chrome
  ok
}
g_p1scale() { # the top tier, 30 windows (places shared), opened by do=open only
  probe
  local n=$(pv tiles) k
  k=$((30 - ${n:-1}))
  ((k > 0)) && openmore $k
  tst V30
  s0
  probe
  local t=$(pv tiles) p=$(pv places) sh=$(pv shared)
  chk "only $t tiles, not 30" ge "$t" 30
  chk "$sh paused as shared, more than windows minus places ($t - $p): a place's front window was dimmed" le "$sh" "$((t - p))"
  mk
  sleep 2.5
  chk "no picture in 2.5 s at $t windows" eval "since | grep -qE 'captured=[1-9]'"
  ok
  tst V31
  url $PG 4
  s0
  goin
  req "do=meter on" 1
  mk
  req "do=scroll 0 -8 4" 5
  req "do=meter off" 0.5
  chk "fewer than 3 meter rows of 114 at 30 windows" ge "$(meterok 114 2)" 3
  chk "an out row" hasnt "out: window"
  ok
}
# A2: started at 60 Hz (--stage60) on a 120 Hz screen: the restart offer, once (NOTW: no test window, the toast is
# still up)
g_p1stage60() {
  tst V60
  local hz=$(swift -e 'import AppKit; print(NSScreen.main?.maximumFramesPerSecond ?? 0)' 2>/dev/null)
  if ((hz >= 100)); then
    M=0
    waitfor "stage: the canvas screen does" 4
    probe
    chk "no restart offer at 60 on a $hz Hz screen" has "stage: the canvas screen does"
    chk "offered $(cnt 'stage: the canvas screen does') times, not once" same "$(cnt 'stage: the canvas screen does')" 1
    chk "no toast" same "$(pv toast)" true
  else WHY="V60 not tested: the screen does $hz Hz"; fi
  ok
}
g_p1arrange() { # moves your tiles: each layout is undone, and the settings of before come back at the next start
  openmore 3
  J2=$(others | head -1)
  tst U05
  s0
  for k in grid profile around recent; do
    mk
    wr "do=arrange $k" "do: arrange $k, [0-9]+ windows, Edit menu now has Undo" 4 0.6
    chk "no arrange $k row" has "do: arrange $k, [0-9]+ windows, Edit menu now has Undo"
    wr "do=undo" "do: undo, " 3 0.3
    chk "no undo of $k" has "do: undo, "
  done
  mk
  press 15 ctrl opt
  waitfor "arrange: fill screen" 4
  sleep 0.5
  chk "no fill row" has "arrange: fill screen"
  wr "do=undo" "do: undo, " 3 0.3
  ok
  tst K10
  s0
  mk
  press 5 ctrl opt
  waitfor "arrange: " 4
  sleep 0.5
  chk "no arrange row by key" has "arrange: "
  wr "do=undo" "do: undo, " 3 0.3
  ok
  tst K09
  s0
  wr "do=arrange grid" "do: arrange grid, " 4 0.6
  req "do=go $J2" 1.2
  mk
  press 124 ctrl opt
  waitfor "jump: to window [0-9]+ by key 22" 4
  chk "no jump by key 22" has "jump: to window [0-9]+ by key 22"
  wr "do=undo" "do: undo, " 3 0.3
  ok
}

g_p1keys() { # four test windows (N4)
  openmore 3
  url $EP 4
  J2=$(others | head -1)
  J3=$(others | sed -n 2p)
  tst K05
  s0
  mk
  mouse double view title
  sleep 0.6
  press 0
  mouse click view empty
  waitfor "rename: window $TW, field closed" 3
  chk "click outside did not commit" has "field closed, your name kept"
  ok
  tst X34
  s0
  mk
  mouse double view title
  sleep 0.6
  press 0
  press 53
  waitfor "field closed, name as it was" 3
  chk "Escape: name changed" has "field closed, name as it was"
  mk
  mouse double view title
  sleep 0.6
  press 51
  press 36
  waitfor "field closed, the page's title again" 3
  chk "empty: not the page title" has "field closed, the page's title again"
  ok
  tst K11
  mk
  req "do=go $J2" 1.2
  req "do=go $J3" 1.2
  wr "do=back" "do: back, history at" 3 0.5
  wr "do=forward" "do: forward, history at" 3
  chk "no back row" has "do: back, history at"
  chk "no forward row" has "do: forward, history at"
  ok
  tst K12
  s0
  mk
  press 38 ctrl opt
  waitfor "modal: switcher open" 3
  chk "no switcher" has "modal: switcher open"
  press 38 ctrl opt
  sleep 0.6
  probe
  chk "switcher still open" same "$(pv modal)" nil
  ok
  tst K13
  s0
  mk
  press 44 ctrl opt
  waitfor "shortcuts: sheet open" 3
  chk "no sheet" has "shortcuts: sheet open"
  press 53
  sleep 0.4
  goin
  mk
  press 44 cmd shift
  sleep 0.8
  chk "sheet opened in a tile" hasnt "shortcuts: sheet open"
  press 53
  ok
  tst K15
  s0
  req "do=shortcuts" 0.6
  mk
  press 53
  waitfor "modal: closed with Escape" 3
  chk "no closed with Escape row" has "modal: closed with Escape"
  ok
  tst K17
  s0
  goin
  mk
  req "do=switcher" 0.6
  press 53
  sleep 0.4
  chk "no switcher Escape row" has "switcher: closed with Escape"
  chk "Chrome not front in 300 ms" within "switcher: closed with Escape" "front: Google Chrome" 300
  ok
  tst X39
  s0
  zoom 30
  mk
  req "do=go $J2" 0.1
  MW=0.1 mouse click view middle
  waitfor "in: window $TW" 4
  probe
  chk "no in row for the clicked tile" has "in: window $TW"
  ok
  tst G14
  s0
  req "do=leave" 0.2
  mouse move view empty
  mk
  film G14 "0 do=pan 0 -20 0.3" "80 do=go $J2"
  probe
  chk "focus $(pv focus) is not the window of key $J2" has "do: go $J2, window $(pv focus)"
  ok
  tst U01
  s0
  mk
  req "do=switcher a" 0.8
  shot u01
  mouse click view 0.5 0.45
  waitfor "switcher: go to window" 3
  chk "no query row" has "do: switcher, query \"a\""
  chk "no go row" has "switcher: go to window"
  ok
  tst U02
  s0
  mk
  req "do=switcher zzzz" 0.8
  shot u02
  chk "rows not 0" has "query \"zzzz\", 0 rows"
  req "do=switcher-close" 0.4
  ok
  tst U03
  s0
  req "do=switcher" 0.6
  mk
  mouse click view 0.05 0.05
  waitfor "modal: closed by a click outside" 3
  chk "no closed by a click outside" has "modal: closed by a click outside"
  ok
  tst U04
  s0
  mk
  req "do=shortcuts" 0.8
  shot u04
  chk "no sheet row" has "do: shortcuts, the sheet shows [0-9]+ rows"
  req "do=shortcuts-close" 0.4
  ok
  tst X36
  s0
  req "do=switcher" 0.6
  probe
  o=$(pv offset)
  mk
  wr "do=pan 0 -8 1" "do: pan done" 5 0.3
  probe
  chk "offset moved under the switcher" same "$(pv offset)" "$o"
  req "do=switcher-close" 0.4
  ok
  tst X35
  s0
  wr "do=state empty" "do: state empty, the look only" 3 0.5
  wr "do=loader-demo fail" "do: loader-demo fail" 3 1
  mk
  press 36
  waitfor "loader-demo: Try Again pressed" 3
  chk "no Try Again row" has "loader-demo: Try Again pressed"
  chk "the new-window menu opened" hasnt "menu: open"
  wr "do=state off" "do: state off, the look only" 3 0.5
  wr "do=toast hello" "do: toast shown" 3 0.3
  req "do=switcher a" 0.6
  mk
  press 36
  waitfor "switcher: go to window" 3
  probe
  chk "no switcher go row" has "switcher: go to window"
  chk "toast gone" same "$(pv toast)" true
  ok
  stack_key_rows
  tst K14
  s0
  wr "hotKeyMods=Control-Option-Command" "hot keys: now Control-Option-Command" 4
  mk
  press 38 ctrl opt
  sleep 0.6
  chk "the old keys still open" hasnt "modal: switcher open"
  press 38 ctrl opt cmd
  waitfor "modal: switcher open" 3
  chk "the new keys do not open" has "modal: switcher open"
  req "do=shortcuts" 0.6
  shot k14
  req "do=shortcuts-close" 0.4
  chk "no hot keys row" has "hot keys: now Control-Option-Command"
  wr "hotKeyMods=Control-Option" "hot keys: now Control-Option$" 4
  ok
}

g_p1menus() {
  url $PG 4
  tst M09
  s0
  wr "do=scale 0.5" "do: scale window" 3 0.6
  zoom 100
  clickin
  mouse click tile 0.986 0.052
  sleep 0.6
  shot m09
  req "do=menukey 53" 0.6
  s0
  wr "do=scale 1" "do: scale window" 3 0.6
  ok
  tst G16
  s0
  goin
  req "do=click 0.986 0.052" 0.6
  mk
  req "do=scroll 0 -6 1" 2.5
  chk "no own surface in 2 s after Chrome closed its menu" eval "has 'capture: window $TW its own surface' || ! has_nomenu"
  chk "an out row" hasnt "out: window"
  req "do=menukey 53" 0.4
  ok # Chrome kept its 3-dot menu open through the scroll.
  tst M08
  url $SEL 3
  s0
  goin
  mk
  req "do=click 0.5 0.5" 1
  req "do=menukey 125" 0.3
  req "do=menukey 36" 0.8
  probe
  chk "an out row" hasnt "out: window"
  chk "reach still on" same "$(pv reach)" false
  sleep 1.5
  chk "a silence row after a list pick on a still page" hasnt "sent nothing 1 s after a new stream"
  # C2: a page's list goes wide on evidence only (A1). 150 ms is a first number: measure it, and compare with the
  # build before d3ecf77.
  ok
  tst M16
  url $SEL 3
  s0
  goin
  mk
  req "do=click 0.5 0.5" 0
  # A4: to the first shown picture; a tile already wide changes its stream in place and logs only the grown row
  waitfor "picture: window $TW, first of the new stream|menu: grown picture shown" 2
  local g=$(numin 'grown picture shown [0-9]+ ms' head)
  [[ -n $g ]] && chk "select list: $g ms from seen to shown (r14 52/105, r15 61)" le "$g" 120
  chk "select list late from the click row" within "do: click window $TW" "picture: window $TW, first of the new stream|menu: grown picture shown" 250
  req "do=menukey 53" 0.6
  # The click row comes 40 ms or more before the press (madeClick), while Chrome builds the popup (measured 145,
  # 201 and 208 ms). The alert is seen 0.4 s after in, before a mark after goin.
  ok
  tst X21
  url $ALERT 1
  s0
  mk
  goin
  waitfor "capture: window $TW part of the stage" 6
  sleep 1
  shot x21a
  chk "an out row" hasnt "out: window"
  chk "no part-of-stage row" has "capture: window $TW part of the stage"
  req "do=menukey 36" 0.6
  press 36
  url $FILEP 3
  goin
  mk
  req "do=click 0.5 0.5" 1.5
  shot x21b
  req "do=menukey 53" 0.6
  press 53
  chk "an out row" hasnt "out: window"
  ok
  tst X40
  url $LINK 3
  s0
  goin
  mk
  film X40 "0 do=mouse move tile 0.3 0.15" "500 do=mouse move tile 0.1 0.5"
  ok
}

g_p1resize() { # the gradient page
  url $PG 4
  tst X11
  s0
  goin
  mk
  mouse click tile 0.0345 0.018 opt
  waitfor "stage: window $TW (is at place|keeps)|size: window $TW sized by Chrome" 6
  sleep 1
  probe # Option-click on the green button
  chk "no stage or size row" has "stage: window $TW (is at place|keeps)|size: window $TW sized by Chrome"
  chk "a blurry row" hasnt "blurry: window $TW"
  sz 0
  ok
  tst R08
  s0
  mk
  mouse click view size
  sleep 0.6
  for k in 1 2 3 4 5; do press 125; done
  press 36
  sleep 0.8
  shot r08a
  for k in 18 29 29 48 18 29 29 36; do press $k; done
  waitfor "toast: Enter a width and height of 200" 3
  chk "no toast for 100x100" has "toast: Enter a width and height of 200"
  mouse click view size
  sleep 0.6
  for k in 1 2 3 4 5; do press 125; done
  press 36
  sleep 0.8
  for k in 18 29 19 21 48 26 22 28 36; do press $k; done
  waitfor "asked 1024x768" 4
  chk "no asked 1024x768" has "asked 1024x768"
  sz 0
  ok
  r11
  tst R12
  s0
  wr "do=scale 0.5" "do: scale window" 3 0.6
  mk
  req "do=menu $JT" 1
  shot r12
  press 53
  chk "no strip menu" has "do: menu of window $TW.*Reset Scale"
  s0
  wr "do=scale 1" "do: scale window" 3 0.6
  ok
}

g_p1bars() {
  tst T09
  s0
  mk
  mouse click view readout
  waitfor "map: the zoom readout, fit all" 3
  chk "no readout row" has "map: the zoom readout, fit all"
  ok
  tst T11
  s0
  req "do=switcher" 0.6
  mk
  mouse click view plus
  sleep 0.6
  chk "no click outside row" has "modal: closed by a click outside"
  chk "plus acted" hasnt "menu: open"
  ok
  tst T07
  s0
  for b in plus all arrange goto keys gear; do
    mouse move view $b
    sleep 0.7
    shot t07-$b
  done
  ok
  u09
  tst U06
  s0
  probe
  a=$(pv scale)
  mk
  req "do=menuitem zoomOut" 0.6
  probe
  a=$(pv scale)
  req "do=menuitem zoomIn" 0.6
  req "do=menuitem zoomIn" 0.6
  probe
  chk "zoom in twice: $a to $(pv scale)" near "$(awk -v a=$a -v b=$(pv scale) 'BEGIN{print b/a}')" 1.96 0.1
  req "do=menuitem fit" 1
  probe
  chk "fit: no scale" ge "$(pv scale)" 0.05
  ok
  tst U07
  s0
  mk
  req "gridStyle=Off" 0.6
  req "snapGrid=false" 0.3
  req "guides=false" 0.3
  shot u07
  chk "not 3 applied rows" same "$(cnt "settings.request: (gridStyle|snapGrid|guides)=.* applied")" 3
  ok
  tst U10
  s0
  mk
  req "ripple=false" 0.4
  wr "do=ripple" "none \(ripple off or Reduce Motion\)" 3
  chk "ripple not off" has "none \(ripple off or Reduce Motion\)"
  ok
  tst U12
  mk
  req "openAtLogin=true" 0.5
  chk "not refused" has "settings.request: openAtLogin=true refused"
  ok
  tst U15
  s0
  mk
  req "do=toast hello" 0.3
  chk "no toast row" has "toast: hello"
  mouse move view empty
  toastgone
  probe
  chk "toast still there at 7 s" same "$(pv toast)" false
  ok
  tst X41
  s0
  req "do=toast hello" 0.6
  mouse move view toast
  sleep 8
  probe
  chk "toast gone under the pointer" same "$(pv toast)" true
  mouse move view empty
  toastgone
  probe
  chk "toast stays after the pointer left" same "$(pv toast)" false
  ok
  tst U16
  s0
  mk
  wr "do=loader-demo fail" "do: loader-demo fail" 3 1
  mouse click view button
  sleep 0.6
  chk "no Try Again row" has "loader-demo: Try Again pressed"
  ok
  tst U17
  s0
  mk
  wr "do=coach" "do: coach, the line again" 3 0.3
  req "do=click 0.5 0.5" 1.5
  wr "do=go $JT" "coach: done" 4
  chk "no coach done row" has "coach: done"
  ok
  tst U18
  s0
  for x in firstrun reopen nochrome notinstalled nodisplay empty; do
    mk
    req "do=state $x" 0
    waitfor "state: .*$x.*forced" 3
    sleep 0.5
    chk "no state row for $x" has "state: .*$x.*forced"
    shot u18-$x
  done
  wr "do=state off" "do: state off, the look only" 3 0.5
  ok
  tst U19
  s0
  wr "do=state empty" "do: state empty, the look only" 3 0.5
  mk
  press 36
  waitfor "menu: open" 3
  chk "no new-window menu" has "menu: open"
  press 53
  wr "do=state off" "do: state off, the look only" 3 0.5
  ok
  tst U20
  s0
  mk
  req "do=loader-demo ok" 0
  waitfor "loader-demo: ok, the placeholder went" 6
  chk "no ok row" has "loader-demo: ok, the placeholder went"
  ok
  tst X44
  s0
  zoom 85
  probe
  chk "clock $(pv clock) at 85%" near "$(pv clock)" 1 0.01
  zoom 95
  probe
  chk "clock $(pv clock) at 95%" near "$(pv clock)" 0 0.01
  zoom 85
  goin
  probe
  chk "clock $(pv clock) in a tile" near "$(pv clock)" 0 0.01
  s0
  zoom 85
  req "do=toast hi" 0.6
  probe
  chk "clock $(pv clock) with a toast" near "$(pv clock)" 0 0.01
  ok
  tst U08
  s0
  mk
  req "fullScreen=false" 2
  probe
  chk "fs still on" same "$(pv fs)" false
  req "fullScreen=true" 2
  probe
  chk "fs not back" same "$(pv fs)" true
  chk "pointer on the stage" same "$(pv onstage)" false
  ok
}

g_qX31() { # quit under load: thirteen tiles or more, opened by do=open only
  probe
  n=$(since | grep -oE "tiles=[0-9]+" | tail -1 | cut -d= -f2)
  k=$((13 - ${n:-1}))
  ((k > 10)) && k=10
  ((k > 0)) && openmore $k
  tst X31
  mk
  OWNIDS=$(grep -oE "new: window [0-9]+ asked" $LOG | grep -oE '[0-9]+' | paste -sd, -)
  pkill -TERM -x Chukki
  quitwait "quit: (out of full screen|full screen exit timed out)"
  chk "no out of full screen row" has "quit: out of full screen in [0-9]+ ms"
  chk "full screen timed out" hasnt "timed out"
  chk "full-screen Spaces $(fsn), before launch $N0" same "$(fsn)" $N0
  quitted $OWNIDS
  ok
}

# A window in focus keeps the pointer and the keyboard until you click outside the window or the tile. Scrolling the
# page must not move the canvas. The header has a button to center the tile.
handrow() { since | grep "do: hand " | tail -1; }
# a number of the last hand row: "flips", "at a flip", "step else", "steps", "longest"
hv() { handrow | grep -oE "$1 [0-9.]+" | tail -1 | grep -oE '[0-9.]+$'; }
hand() {
  local n=$(cnt "do: hand .* x ")
  req "do=hand $*" 0
  local i
  for i in {1..100}; do
    (($(cnt "do: hand .* x ") > n)) && break
    sleep 0.1
  done
  sleep 0.2
}
# $1 name, $2 $3 the point of the tile to start at, $4 $5 one step out, $6 steps out and as many back (at 90%: at
# 100% the window covers the screen)
edge() {
  zoom 90
  clickin
  mk
  mouse move tile $2 $3
  hand $4 $5 $6
  probe
  chk "$1 out: $(handrow | sed 's/.*do: hand//')" same "$(hv flips)" 1
  chk "$1 out: the pointer you see jumped $(hv 'at a flip') pt" le "$(hv 'at a flip')" 2.5
  chk "$1 out: held $(hv longest) ms" le "$(hv longest)" 24
  chk "$1 out: not on the canvas" same "$(pv inside)" nil
  chk "$1 out: the window is not yours" same "$(pv away)" $TW
  hand $(calc -1 \* $4) $(calc -1 \* $5) $6
  probe
  chk "$1 in: $(handrow | sed 's/.*do: hand//')" same "$(hv flips)" 1
  chk "$1 in: the pointer you see jumped $(hv 'at a flip') pt" le "$(hv 'at a flip')" 2.5
  chk "$1 in: held $(hv longest) ms" le "$(hv longest)" 24
  chk "$1 in: not in the window" same "$(pv inside)" $TW
  chk "$1: $(cnt "out: window $TW") out rows, not 1" same "$(cnt "out: window $TW")" 1
  chk "$1: $(cnt "back in: window $TW") back in rows, not 1" same "$(cnt "back in: window $TW")" 1
}
g_p0feel() {
  url $SY 4
  tst E01
  s0
  edge top 0.5 0.012 0 -1.5 28
  ok # the tab strip's edge, where most of the exits in a real log happened (59 in all)
  tst E02
  s0
  edge left 0.006 0.5 -1 0 28
  ok
  tst E03
  s0
  edge right 0.994 0.4 1 0 28
  ok
  tst E04
  s0
  edge bottom 0.5 0.995 0 1 14
  ok
  tst E05
  s0
  goin
  mk
  req "do=scroll 0 -6 0.3" 1
  probe
  chk "control: a scroll in the window did not move the page: $(ptitle)" ge "$(page sy)" 20
  y0=$(page sy)
  req "do=fingers 4 4" 0
  waitfor "out: window $TW why=fingers" 3
  probe
  o=$(pv offset) # a 4 finger touch that is no tap
  chk "no out row for the fingers" has "out: window $TW why=fingers"
  chk "the window is no longer yours" same "$(pv away)" $TW
  req "do=pan 0 -6 0.5" 1.5
  probe # a scroll with no move before it
  chk "no back in row" has "back in: window $TW"
  chk "the canvas moved: offset $(pv offset), was $o" same "$(pv offset)" "$o"
  chk "a pan row" hasnt "pan: [0-9]+ events moved"
  chk "not in the window" same "$(pv inside)" $TW
  chk "the page did not scroll on: $(ptitle), was $y0" ge "$(page sy)" $((${y0:-0} + 20))
  ok
  tst E06
  s0
  goin
  mk
  req "do=fingers 3 3" 0
  waitfor "out: window $TW why=fingers" 3
  mouse move tile 0.6 0.6
  sleep 0.3
  probe
  chk "no back in row after the move" has "back in: window $TW"
  chk "not in the window" same "$(pv inside)" $TW
  ok
  tst E07
  s0
  goin
  mk
  activate com.apple.finder
  waitfor "out: window $TW why=other app" 3
  probe
  chk "no out row for the other app" has "out: window $TW why=other app"
  chk "the window is no longer yours" same "$(pv away)" $TW
  sleep 21
  open -a $APP
  sleep 1.5
  mk
  mouse move tile 0.4 0.4
  sleep 0.4
  probe # past the 20 s of the resume
  chk "no back in row after 21 s in another app" has "back in: window $TW"
  chk "not in the window" same "$(pv inside)" $TW
  ok
  # E09: the tile's bottom edge 60 points below the screen's. The pointer you see stops at the screen's edge, as
  # at any screen edge: no way out there, so no in and out on each move.
  tst E09
  s0
  zoom 100 below
  clickin 0.5 0.5
  mk
  hand 0 8 100 past
  probe
  y=$(handrow | grep -oE 'seen at [0-9]+,[0-9]+' | grep -oE '[0-9]+$')
  ym=$(handrow | grep -oE ' of [0-9]+,[0-9]+' | grep -oE '[0-9]+$')
  chk "no hand row" has "do: hand 0,8 x 100"
  chk "the pointer went in and out at the screen's edge: $(handrow | sed 's/.*do: hand//')" same "$(hv flips)" 0
  chk "an out row at the screen's edge" hasnt "out: window $TW"
  chk "not in the window" same "$(pv inside)" $TW
  chk "the pointer you see is at y=$y, past the screen's edge $ym" le "${y:-9999}" "${ym:-0}"
  chk "the pointer you see stopped short of the edge: y=$y of $ym" ge "${y:-0}" $((${ym:-9999} - 4))
  ok
  # E10, E11: a fast hand (12 points a move, 1,500 points a second). The way out is taken in the same move: no
  # run-on over the hidden display, no stop at its edge.
  tst E10
  s0
  edge "fast top" 0.5 0.2 0 -12 20
  ok
  tst E11
  s0
  edge "fast left" 0.1 0.5 -10 0 19
  # 3 moves past the edge: with only the last move outside, the hand row was written before the way out
  # (gate-final: flips 0, then out)
  ok
  tst E08
  s0
  zoom 60
  mouse move view empty
  sleep 0.4
  probe
  chk "the centre mark shows at $(pv centre), not 0, with the pointer off the strip" near "$(pv centre)" 0 0.01
  mouse move view title
  mouse move view focus
  sleep 0.4
  probe
  chk "the centre mark shows at $(pv centre), not 1, with the pointer on it" near "$(pv centre)" 1 0.01
  # two moves, as S05: the first move after a pointer jump is the view's "entered", not a "moved" (gate of 07:14:
  # every mark at 0)
  shot e08
  mouse click view focus
  sleep 1.2
  probe
  chk "the centre mark did not bring the window to 100%: scale $(pv scale)" near "$(pv scale)" 1 0.01
  chk "focus not W" same "$(pv focus)" $TW
  ok
  # E15 to E17. A title click, then a scroll with no move of the pointer.
  tst E15
  s0
  zoom 60
  probe
  y0=$(page sy)
  mk
  mouse click view title
  sleep 1
  probe
  o=$(pv offset)
  # since 55f0b17: it goes in where it is
  chk "the pointer did not go into the window at the landing" same "$(pv inside)" $TW
  req "do=scroll 0 -6 0.5" 1.5
  probe
  chk "the canvas moved: offset $(pv offset), was $o" same "$(pv offset)" "$o"
  chk "a pan row" hasnt "pan: [0-9]+ events moved"
  chk "not in the window" same "$(pv inside)" $TW
  chk "the page did not scroll: $(ptitle), was $y0" ge "$(page sy)" $((${y0:-0} + 20))
  ok
  tst E16
  s0
  zoom 60
  probe
  y0=$(page sy)
  mk
  film E16 "0 do=mouse click view title" "220 do=pan 0 -6 1" "1900 do=probe"
  req "do=scroll 0 -6 0.5" 1.5
  probe # the scroll begins in the flight; do=pan stops when the pointer goes in, do=scroll goes on in the page
  chk "the scroll did not begin in the flight" has "do: pan 0 -6 1 on the canvas"
  chk "a pan row" hasnt "pan: [0-9]+ events moved"
  chk "the view did not land at 100%: $(pv scale)" near "$(pv scale)" 1 0.01
  chk "not in the window" same "$(pv inside)" $TW
  chk "the page did not scroll: $(ptitle), was $y0" ge "$(page sy)" $((${y0:-0} + 20))
  ok
  tst E17
  s0
  mouse click view title
  sleep 1
  probe
  o=$(pv offset)
  mk
  req "do=pan 0 -6 0.5" 1.2
  probe # at 100% the pointer stays on the title strip
  chk "the canvas moved: offset $(pv offset), was $o" same "$(pv offset)" "$o"
  chk "no pan went out" has "do: pan done"
  chk "the window is no longer yours" same "$(pv focus)" $TW
  ok
}

g_p0heal() { # a state with no way out heals itself
  url $PG 3
  # E12: a tile drag whose mouse-up never comes. Before: every hot key refused until the next press.
  tst E12
  s0
  zoom 60
  probe
  read x y w h <<<"$(vrect)"
  v=$(awk -v h=$h 'BEGIN{printf "%.4f", -14/h}')
  d=$(awk -v w=$w 'BEGIN{printf "%.4f", 0.3+200/w}')
  mk
  req "do=dropup" 0.2
  MW=0.3 mouse drag tile 0.3 $v $d $v
  waitfor "press: no button is down and no mouse-up came: the tile drag ends here" 4
  probe
  chk "control: no mouse-up was dropped" has "do: dropup, one mouse-up dropped"
  chk "no row for the lost mouse-up" has "press: no button is down and no mouse-up came: the tile drag ends here"
  chk "the drag is still open: press=$(pv press)" same "$(pv press)" none
  req "do=go $JT" 1
  chk "a hot key refused after the lost mouse-up" hasnt "during a drag, not taken"
  chk "no go row" has "do: go $JT, window $TW"
  wr "do=undo" "do: undo, " 3 0.3
  chk "the drag that ended by itself cannot be undone" has "do: undo, Undo Move done"
  ok
  # E13: a window Chrome keeps in full screen. Before: a held picture and no word why.
  tst E13
  s0
  mk
  req "do=full keep" 0
  waitfor "stage: window $TW is still in full screen after 15 looks" 15
  sleep 0.5
  probe
  chk "no still in full screen row" has "stage: window $TW is still in full screen after 15 looks"
  chk "the strip does not say full screen: note=$(pv note)" same "$(pv note)" "Full_screen_in_Chrome._Leave_full_screen_there_to_see_it_here."
  shot e13
  mk
  req "do=full off" 0
  waitfor "stage: window $TW is at place" 25
  sleep 0.8
  probe
  chk "the window did not come back to its place" has "stage: window $TW is at place"
  chk "the strip still says: note=$(pv note)" same "$(pv note)" nil
  ok
  # E14: a window that comes after Stop sharing. Before: no stream, no Stale look, nothing to click.
  tst E14
  s0
  local first=$TW n
  mk
  req "do=stopshare" 0.5
  req 'do=open incognito' 0
  waitfor "new: window [0-9]+ asked" 15
  n=$(since | grep -oE 'new: window [0-9]+ asked' | tail -1 | grep -oE '[0-9]+')
  waitfor "stage: window $n is at place" 8
  waitfor "paused: window $n has no stream while capture is stopped" 8
  waitfor "paused: window $first has no stream while capture is stopped" 4
  sleep 0.5
  tw
  probe
  chk "no new window after Stop sharing" diff_ "${n:-$first}" "$first"
  chk "the new window is not Stale: paused=$(pv paused)" same "$(pv paused)" stale
  chk "the first window is not Stale" has "paused: window $first has no stream while capture is stopped"
  shot e14
  mk
  for i in 1 2 3 4; do
    mouse click tile 0.5 0.5
    has "do: mouse click tile 0.5 0.5 refused" || break
    sleep 3
    mk
  done # a system notice over the screen (Notification Centre): the hook waits, as a hand would
  waitfor "paused: window $n has pictures again" 8
  sleep 1
  probe
  chk "no click row on the Stale window" has "paused: click on window $n \(stale\)"
  chk "the new window has no pictures after the click" has "paused: window $n has pictures again"
  chk "windows still Stale after the click: $(pv stale)" same "$(pv stale)" 0
  chk "capture still held: $(pv held)" same "$(pv held)" false
  chk "paused=$(pv paused) after the click" same "$(pv paused)" nil
  ok
}

g_p0picks() { # several windows at once (Sources/Picks.swift). Only windows that do=open made are ever closed here
  local z
  # E18: Command-click selects and does nothing else; the same click again takes it out; Escape ends it
  tst E18
  openmore 3
  s0
  mouse click view all
  sleep 0.8
  probe
  z=$(pv scale)
  tst E18
  mouse click view middle cmd
  mouse click view own1 cmd
  mouse click view own2 cmd
  probe
  chk "not 3 selected: picks=$(pv picks) marks=$(pv marks)" same "$(pv picks) $(pv marks)" "3 3"
  chk "the view moved: $(pv scale), was $z" same "$(pv scale)" "$z"
  chk "went into a window" same "$(pv inside)" nil
  shot e18
  mouse click view own1 cmd
  probe
  chk "a second Command-click did not take it out: picks=$(pv picks)" same "$(pv picks)" 2
  press 53
  probe
  chk "Escape did not end it: picks=$(pv picks) marks=$(pv marks)" same "$(pv picks) $(pv marks)" "0 0"
  press 0 cmd
  probe
  chk "Command-A: picks=$(pv picks)" ge "$(pv picks)" 4
  mouse click view empty
  probe
  chk "a click on the canvas did not end it: picks=$(pv picks)" same "$(pv picks)" 0
  ok
  # E19: a right-click on the picture of a window opens its menu; on one of several, the menu of them all; Arrange
  # takes only the selected ones
  tst E19
  s0
  mouse click view all
  sleep 0.8
  mouse right view middle
  sleep 0.4
  chk "no menu on the window" has "menu: window $TW, right-click, 1 windows"
  press 53
  sleep 0.3
  mouse click view middle cmd
  mouse click view own2 cmd
  mouse right view middle
  sleep 0.4
  chk "no menu of both" has "menu: window $TW, right-click, 2 windows"
  press 53
  sleep 0.3
  probe
  chk "the menu ended the selection: picks=$(pv picks)" same "$(pv picks)" 2
  press 5 ctrl opt
  sleep 1.2
  chk "not only the 2 were arranged" has "arrange: Grid, 2 windows"
  probe
  chk "the selection went with the layout: picks=$(pv picks)" same "$(pv picks)" 2
  shot e19
  wr "do=undo" "do: undo, " 3 0.6
  chk "no undo" has "do: undo, Undo Arrange done"
  press 53
  s0
  mouse click view all
  sleep 0.8
  mk
  mouse click view middle cmd
  mouse click view own1 cmd
  MW=0.8 mouse drag view middle empty
  chk "the drag made a stack" hasnt "stack: \["
  probe
  chk "the drag ended the selection: picks=$(pv picks)" same "$(pv picks)" 2
  wr "do=undo" "do: undo, " 3 0.6
  chk "no undo of the move" has "do: undo, Undo Move done"
  press 53
  ok
  # E22: a Shift-drag over empty canvas draws a box: what it touches is selected, the view stays; a Shift-click
  # takes one out; the bar's mark ends it
  tst E22
  s0
  mouse click view all
  sleep 0.8
  probe
  z=$(pv scale)
  mouse drag view empty 0.98 0.02 shift
  probe
  chk "the box selected nothing: picks=$(pv picks)" ge "$(pv picks)" 1
  chk "the view moved: $(pv scale), was $z" same "$(pv scale)" "$z"
  chk "the box moved a window" hasnt "move: "
  shot e22
  press 53
  mouse click view own1 shift
  mouse click view own2 shift
  probe
  chk "Shift-click: picks=$(pv picks)" same "$(pv picks)" 2
  mouse click view donepicks
  probe
  chk "the bar's mark did not end it: picks=$(pv picks)" same "$(pv picks)" 0
  ok
  # E23: Command-Option-C copies the page's address (a pasteboard of the test's own), the menu says how many;
  # Share shows the Mac's menu
  tst E23
  url chrome://version 3
  s0
  mouse click view middle cmd
  press 8 cmd opt
  sleep 1
  probe
  chk "no link: $(pv link)" same "${$(pv link)%/}" "chrome://version"
  chk "no word of it" has "toast: Link copied"
  press 53
  mouse click view all
  sleep 0.8
  mouse click view middle cmd
  mouse click view own1 cmd
  mouse click view sharepicks
  sleep 1.5
  chk "no share menu" has "share: the menu shows"
  shot e23
  press 53
  sleep 0.4
  press 53
  ok
  # E20: the bar's Stack, then its Close, then Command-Delete: the selected windows go, the test window stays
  stack_pick_rows
  # E21: View > Show Frame Rate while the page scrolls: Chrome's, the canvas's and the display's numbers, in the
  # box and in the log
  tst E21
  local slow=
  url $PG 4
  s0
  req "do=menuitem meter" 1
  goin
  mk
  req "do=scroll 0 -8 4" 2.6
  shot e21
  sleep 2
  chk "no row with all three numbers" has "meter: chrome=1[0-9][0-9] canvas=1[0-9][0-9] display=[0-9]+ idle=[0-9]+ unseen=[0-9]+ gap=[0-9]+ms delay=[0-9.]+ms"
  slow=$(since | grep -oE "meter: chrome=1[12][0-9] canvas=1[12][0-9] display=[0-9]+" | awk -F= '$NF<108' | head -1)
  [[ -n $slow ]] && chk "your screen does not show the pictures: $slow" false
  WHYN="$(since | grep -oE 'meter: chrome.*' | tr '\n' ';')"
  print "INFO E21 $WHYN" >>$O/results.txt
  req "do=leave" 0.2
  mk
  req "do=menuitem meter" 0.5
  chk "it does not go off" has "meter: off"
  ok
}

# ======================= order =======================
typeset -A IDS FLAG
IDS=(realkeys "H01 H02 H03 H04 H05 H06 H07 H08" sides "R27 K01 B51" bars "B53" video "V01 V02 V03" page "N01 N02 N03" player "N04 N05" pagequit "N06" pagequit2 "N07" pagequit3 "N08" pageclose "N09" youtube "N11" pageagain "N12" crossings "N13" tabout "C13" minpic "C17" drm "C18" moveout "C19 C20 C21" pips "C22" saver "C23" sharp "C32" dismiss "C34 C35" closeall "C24" playbar "C25 C33 C31" boxes "C37" eq "C36" eqlooks "C39 C40" song "C38" dragout "C26 C27" corner "C28 C29" newrows "C28 C29 C25 C26 C27 C22 C19 C20 C21 C23 C32 C34 C35 C24" apart "C14 C15 C16" jumps "N10" menubutton "M21 M22 M27 M28" steady "C09" lateswitch "C12" headstill "C10" headhand "C11" sites "C01 C02 C03 C04 C05 C06 C07 C08" g09 G09 dip "D1 D2 D3 D4 D5 D6 D7 D8 D9 D10 D11 D12" d1 D0 p0feel "E01 E02 E03 E04 E05 E06 E07 E08 E09 E10 E11 E15 E16 E17" p0heal "E12 E13 E14" p0leak "L01" p0burst "L02" y08 "Y08" p0launch "L03" smcame "B41" colour "B42 B43" omni "B44 B50" drag "B45 B46 B47 B48 B49" wsload "W90" switch "L04" hold "hold" p0mini "P01 P02 P03 P04" load "load" smfull "smfull" dpip "S24" edge "Z05 Z06 Z07 Z20 Z14" p0full "Z01 Z02 Z03 Z13 Z04 Z05 Z06 Z07 Z20 Z14 Z21 Z08 Z15 Z16 Z17 Z09 Z18near Z18focus Z19 Z11 Z12" p0click "E24 E25 E26" p0hand "E27 E29 E30 E31 E28" paste "Z18near Z18focus" bench "bench" looks "looks" p0picks "E18 E19 E22 E23 E20 E21"
  work "F02 F33 R11" feel "F34 F35 F39 F36 T12" samezoom "F35 F39" hotkeys F37 themes U09 edges "F02 F03 F04 F05 F06 F08 F07" qX32 X32 p0focus "F01 F02 F33 F03 F04 F05 F06 F08 F07 F09 F10 F11 F12 F14 F13 F15 F16 X01 X03 X04 F26 F31 F19 F20 F21"
  p0scroll "G01 G02 G03 G04 G05 G07 G08 G10 G11 X05 G06 R21 G09 R22"
  p0keys "K03 K04 K06 K07 K08 R05"
  p0menus "M01 M02 M07 M03 M04 M15 M05 M06 X15 Y07"
  p0resize "R01 R14 R26 R03 R02 R04 R06 R07 X09 X12 X13 X10 R09 R13"
  p0bars "T01 T02 T03 T04 T05 T08 T06"
  quick "Q01 Q02 Q03 Q04 Q05 Q06" p0stage "S23 S20 S21 S22" p0many R23 p0space Y06 qW1 W01 qW2 W02 qW3 W03 p0e2e "K01 K02 M14" p0windowed R20
  qY01 "Y01 Y04" qY02 Y02 qY03 Y03 qY05 Y05 qX27 X27 qX28 X28 qX29 X29
  p1canvas "X02 F17 F22 F23 F30 G12 G13 X06 X16 X17 X18 X24 S02 S03 S05 S06 S07 S09 S10 M11 Y09 Y13 S04 R25 Y14 X25 X19 X20 Y08 S01"
  p1keys "K05 X34 K11 K12 K13 K15 K17 X39 G14 U01 U02 U03 U04 X36 X35 K16 S13 S15 S14 M10 K14"
  p1menus "M09 G16 M08 M16 X21 X40" p1resize "X11 R08 R11 R12"
  p1bars "T09 T11 T07 U09 U06 U07 U10 U12 U15 X41 U16 U17 U18 U19 U20 X44 U08"
  p1arrange "U05 K10 K09" p1break "B01 B03 B13" p1scale "V30 V31" p1stage60 V60 qX30 X30 qX31 X31)
FLAG=(headstill "--hooks --head $O/shots" headhand "--hooks --head $O/shots" p0e2e --e2e p0windowed "--hooks --windowed" p1stage60 "--hooks --stage60")
ORDER=(p0feel p0heal p0picks p0full p0click omni drag p0focus p0scroll p0keys p0menus p0resize p0bars p0stage p0many p0space p0e2e p0windowed qY01 qY02 qY03 qY05 qW1 qW2 qW3 qX27 qX29 qX28 p1canvas p1keys p1menus p1resize p1bars p1arrange p1break p1scale p1stage60 qX30 qX31)
NOTWG=(p0space p0e2e qX27 p1stage60)
if [[ $1 == --list ]]; then
  for g in $ORDER; do print "$g: ${IDS[$g]}"; done; exit 0
fi
if (($#)); then RUN_GROUPS=("$@"); else RUN_GROUPS=($ORDER); fi
trap finish EXIT
trap 'exit 130' INT TERM
cd $D || exit 1
preflight
for G in $RUN_GROUPS; do
  [[ -n ${IDS[$G]} ]] || {
    say "NOTE: no group $G"; continue
  }
  if [[ $G == qX28 && $TEST_OSA != 1 ]]; then
    say "NOTE: qX28 skipped (osascript quit asks for Automation access: set TEST_OSA=1)"; continue
  fi
  say "# group $G: ${IDS[$G]}"
  NOTW=0
  ((${NOTWG[(Ie)$G]})) && NOTW=1
  if [[ $G == qX27 ]]; then
    g_qX27; continue
  fi
  # p0menus: a window in focus mode sits in the stage's corner and Chrome keeps its menus inside it (Z12); these
  # rows are for a window elsewhere on the canvas, whose menus go past its edge
  [[ $G == p0menus || $G == menubutton ]] && defaults write app.chukki.mac noCorner -bool true
  if ! start ${=FLAG[$G]:---hooks} ${=TEST_MORE}; then
    for id in ${=IDS[$G]}; do fail $id "group $G: the app or the test window did not start"; done
    stop; continue
  fi
  g_$G
  stop
done
