"""Turns a copy of the sources into the off-screen test app. Runs in the copy's top folder (tests/offscreen.sh)."""
import glob
import os
import re


def swap(path, old, new):
    with open(path) as f:
        text = f.read()
    text, count = re.subn(old, new, text)
    assert count == 1, (path, old, count)
    with open(path, "w") as f:
        f.write(text)


# min_count: how many there are now. Fewer means that one is written another way and reaches the real thing: look at it,
# then set the number. More is fine.
def swap_all(paths, old, new, min_count=1):
    total = 0
    for path in paths:
        with open(path) as f:
            text = f.read()
        updated, count = re.subn(old, new, text)
        total += count
        if count:
            with open(path, "w") as f:
                f.write(updated)
    assert total >= min_count, (old, total, min_count)


sources = glob.glob("Sources/*.swift")
# A pool for each group: with one for all, every picture stayed until the end, 5 to 8 GB. Keys has none: it makes an
# AppDelegate, whose signal source traps when it is freed before the app has started.
groups = ["Stacks", "Switches", "Card", "FirstRun", "Settings", "NextGen", "Conceal", "Perf", "Glass"]
only = [g for g in os.environ.get("ONLY", "").split(",") if g]
mine = os.environ.get("MINE", "app.chukki.offscreen")  # the settings of this run, so that two can go side by side
assert set(only) <= {*groups, "Keys"}, only
calls = [f"autoreleasepool {{ render{g}() }}" for g in groups if not only or g in only]
if not only or "Keys" in only:
    calls.insert(1 if calls else 0, "renderKeys()")
tests = "; ".join(calls)
tests = "screenLocked = { false }; " + tests  # the same waits on a locked Mac
offscreen = 'ProcessInfo.processInfo.environment["STACK_OUT"] != nil'

# The self-check runs the tests and ends there. The canvas has no window, no display link and no Chrome.
swap("Sources/SelfCheck.swift", r"( +)playCheck\(\)\n", rf"\1playCheck()\n\1if {offscreen} {{ {tests}; exit(0) }}\n")
swap(
    "Sources/CanvasView.swift",
    r"( +)AXUIElementSetMessagingTimeout\(AXUIElementCreateSystemWide\(\), 1\)",
    rf"\1if {offscreen} {{ layer = CALayer(); return }}\n\g<0>",
)
swap("Sources/CanvasView+Tiles.swift", r"func add\(id: CGWindowID, window: SCWindow,", "func add(id: CGWindowID, window: SCWindow?,")
swap_all(
    ["Sources/StackTests.swift", "Sources/CardTests.swift", "Sources/ShortcutTests.swift", "Sources/NextGenTests.swift",
     "Sources/ConcealTests.swift", "Sources/GlassTests.swift", "Sources/FirstRunTests.swift", "Sources/PerfTests.swift"],
    r"nil2\(\)",
    "nil",
    min_count=197,
)
for _p in glob.glob("Sources/*.swift"):
    with open(_p) as _f:
        assert "nil2()" not in _f.read(), f"leftover nil2() in {_p}"
swap_all(sources, r"(\bt|\$0|\bu|\bf|\blocked)\.window != nil", r"\1.id > 0", min_count=75)
swap("Sources/Stacks.swift", r"private func sayOpener", "func sayOpener")
swap(
    "Sources/SettingsWindow.swift",
    r"@State private var categoryFilter: ThemeCategory\? = nil",
    "static var testInitialCategory: ThemeCategory? = nil\n    @State private var categoryFilter: ThemeCategory? = AppearancePane.testInitialCategory",
)
# A window that is never shown is on no Space.
swap("Sources/CanvasView+Input.swift", r"guard window\?\.isOnActiveSpace == true else \{ return \}\n(\s*hotNow = true)", r"\1")

# A screen that is not Retina.
swap("Sources/CanvasView+Camera.swift", r"\(window\?\.backingScaleFactor \?\? 2\) < 2", "testPlain")
swap("Sources/CanvasView+Camera.swift", r"    var nearReach: CGFloat", "    var testPlain: Bool { bounds.width > 3000 }\n    var nearReach: CGFloat")
# Each row is written at once, so a crash shows where it happened.
swap("Sources/main.swift", r"( +)signal\(SIGTRAP\)", r"\1setvbuf(stdout, nil, _IOLBF, 0)\n\g<0>")

# Its own settings, and nothing on the screen: no Dock icon, no window in front, never the active app.
swap("scripts/build.sh", r"app\.chukki\.mac", mine)
# Its own files too: with the app's folder it could write your layout and show your images in the test pictures.
swap_all(sources, r"\"Chukki/", f'"{mine}/', min_count=6)
swap("scripts/build.sh", r"<key>NSHighResolutionCapable</key><true/>", r"\g<0><key>LSUIElement</key><true/>")
swap_all(sources, r"makeKeyAndOrderFront\(nil\)", "displayIfNeeded()", min_count=17)
swap_all(sources, r"orderFront\(nil\)", "displayIfNeeded()", min_count=2)
swap_all(sources, r"NSApp\.activate\(ignoringOtherApps: true\)", "()", min_count=23)
swap("Sources/CanvasView+Pointer.swift", r"CGWarpMouseCursorPosition\(p\)", "()")
swap("Sources/CanvasView+Pointer.swift", r"\n( +)CGAssociateMouseAndMouseCursorPosition\(1\)", r"\n\1()")
swap_all(["Sources/Switcher.swift", "Sources/Scenes.swift"], r"back\?\.activate\(\)", "()", min_count=2)
swap("Sources/AppStates.swift", r"\(\)\n\s*window\?\.displayIfNeeded\(\)\n\s*window\?\.makeFirstResponder\(self\)\n", "\n")
# Glass needs the screen, so it is drawn in its solid look.
swap("Sources/Tokens.swift", r"SystemPrefsCache\.reduceTransparency \}", "drawSolid }")
# A hidden display that is not there, for see-through glass.
swap("Sources/Backgrounds.swift", r"stage: !stages\.isEmpty\)", "stage: testStage)")
swap("Sources/CanvasView+Stage.swift", r"let hasStage = !stages\.isEmpty", "let hasStage = !stages.isEmpty || testStage")
swap("Sources/CanvasView.swift", r"var glassOn = false", "var testStage = false, glassOn = false")
# The main screen is the one you work on, and it changes under a test when you go to another one.
swap("Sources/Backgrounds.swift", r"\(window\?\.screen \?\? NSScreen\.main\)\?\.frame \?\? bounds", "testScreen ?? bounds")
swap("Sources/CanvasView.swift", r"var filling = false", "var testScreen: CGRect?\n    var filling = false")
# Desktop's picture is the test's own, never the one on this Mac's screen.
swap("Sources/Backgrounds.swift", r"guard CGPreflightScreenCaptureAccess\(\) else", "guard getppid() < 0 else")
# The same answers on every Mac, GitHub's small virtual screen with Reduce Motion and Reduce Transparency on included:
# the window of the tests is wider than that screen, and the part past its edge counted as a Dock.
swap("Sources/Tokens.swift", r"SystemPrefsCache\.increaseContrast \}", "false }")
# a canvas that nobody sees, without a swipe on the Mac
swap("Sources/CanvasView+LOD.swift", r"var outOfSight: Bool \{\n", "var outOfSight: Bool { testAway ||\n")
swap("Sources/CanvasView+LOD.swift", r"var slidingIn: Bool \{\n", "var slidingIn: Bool { testSlide ||\n")
# a finger on the button, without the mouse
swap("Sources/CanvasView+Pointer.swift", r"CGEventSource\.buttonState\(\.hidSystemState, button: \.left\)", "testFinger")
swap_all(["Sources/Shelf.swift"], r"(?:win|window\?)\.screen(?=\s*(?:,|else))", "NSScreen?.none", min_count=2)
swap("Sources/Geometry.swift", r"SystemPrefsCache\.reduceMotion", "false")
swap("Sources/SettingsWindow.swift", r"SystemPrefsCache\.reduceMotion", "false")
swap(
    "Sources/CanvasView.swift",
    r"(private static var _tileSize: CGSize = \{\n)(\s+)guard let s = canvasScreen\(\) else \{ return CGSize\(width: 1440, height: 900\) \}\n.*\n",
    r"\1\2CGSize(width: 1728, height: 1085)\n",
)
# Offscreen tests must keep the canonical 1728x1085 tileSize instead of adopting the host VM's screen size.
swap(
    "Sources/CanvasView.swift",
    r"( +self\.layoutZones\(\)\n)( +)self\.adaptToCurrentDisplay\(\)",
    r"\1\2()",
)
