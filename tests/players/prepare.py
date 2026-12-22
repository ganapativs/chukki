"""Turns a copy of the sources into the player test app. Runs in the copy's top folder (tests/players.sh)."""
import re


def swap(path, old, new, times=1):
    with open(path) as f:
        text = f.read()
    text, count = re.subn(old, new, text)
    assert times is None or count == times, (path, old, count)
    with open(path, "w") as f:
        f.write(text)


players = 'CommandLine.arguments.contains("--players")'
swap(
    "Sources/main.swift",
    r"let app = NSApplication\.shared\n",
    rf"if {players} {{ runPlayers(); logQueue.sync {{}}; exit(0) }}\n\g<0>",
)
swap(
    "Sources/CanvasView.swift",
    r"( +)AXUIElementSetMessagingTimeout\(AXUIElementCreateSystemWide\(\), 1\)",
    rf"\1if {players} {{ layer = CALayer(); return }}\n\g<0>",
)
swap("Sources/CanvasView+Tiles.swift", r"func add\(id: CGWindowID, window: SCWindow,", "func add(id: CGWindowID, window: SCWindow?,")
swap("Sources/VideoPart.swift", r"private\(set\) var part =", "var part =")
swap("Sources/PlayerTests.swift", r"nil2\(\)", "nil", times=None)
for name in ["CanvasView+Tiles", "CanvasView+Stage", "MediaCoordinator", "PlayBar"]:
    swap(f"Sources/{name}.swift", r"(\bt|\$0|\bu)\.window != nil", r"\1.id > 0", times=None)
