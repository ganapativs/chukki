// Copy: every string a person can read in Chukki, grouped as DESIGN.md section 11 groups them; menus in title case,
// messages in sentence case. One table (Copy.keys) gives the menus their titles and keys, the shortcut sheet its
// rows and the tooltips their keys. Theme and colour names stay with their data (Themes.swift, Tokens.swift). One
// term per thing: "Window" (never "tile", "card" or "picture"), "Stack" (never "pile"), "Canvas", "Go to" (matches
// Go to Window…). No inside words reach a person: never "stage", "hidden display", "AX" or "stream". Log rows are
// not here.
import AppKit

enum Copy {
    /// How a command's key is held: Command combinations, the hot-key modifiers of Settings > Shortcuts
    /// (Control-Option, or Control-Option-Command), or none.
    enum Mods { case cmd(NSEvent.ModifierFlags), hot, none }
    /// A command or a gesture. key: the key equivalent (a gesture: how you do it). group: its group in the
    /// shortcut sheet, nil = menus only. symbol: a gesture's SF Symbol.
    struct Key { let id: String, title: String, key: String, mods: Mods, group: String?, symbol: String? }
    private static func k(
        _ id: String, _ title: String, _ key: String = "", _ mods: Mods = .none, _ group: String? = nil
    ) -> Key { Key(id: id, title: title, key: key, mods: mods, group: group, symbol: nil) }
    private static func g(_ id: String, _ title: String, _ how: String, _ symbol: String, _ group: String) -> Key {
        Key(id: id, title: title, key: how, mods: .none, group: group, symbol: symbol)
    }

    // The shortcut sheet's six groups, in reading order (three columns of two).
    static let move = "Move around", jump = "Go to", windows = "Windows", arrange = "Arrange", stacks = "Stacks",
        app = "App"
    // two columns in Settings, which scrolls, three in the sheet
    static let groups = [move, jump, app, windows, arrange, stacks]

    static let keys: [Key] = [
        // Chukki menu
        k("about", "About Chukki"), k("update", "Check for Updates\u{2026}"),
        k("settings", "Settings\u{2026}", ",", .cmd(.command), app),
        k("hide", "Hide Chukki", "h", .cmd(.command), app),
        k("hideOthers", "Hide Others", "h", .cmd([.command, .option]), app), k("showAll", "Show All"),
        k("quit", "Quit Chukki", "q", .cmd(.command), app),
        // File
        k("newWindow", "New Window", "n", .cmd(.command), windows),
        k("newIncognito", "New Incognito Window", "n", .cmd([.command, .shift]), windows),
        k("reopen", "Reopen Last Closed", "t", .cmd([.command, .shift]), windows),
        k("copyLink", "Copy Link", "c", .cmd([.command, .option]), windows),
        k("share", Strip.share, "e", .hot, windows), k("closeWindow", "Close Window", "w", .hot, windows),
        // Edit. Cut, Copy, Paste and Select All are not in the deck; the switcher's field and the rename
        // field need them (a text field takes those keys from the Edit menu).
        k("undo", "Undo", "z", .cmd(.command), arrange), k("redo", "Redo", "z", .cmd([.command, .shift]), arrange),
        k("cut", "Cut", "x", .cmd(.command)), k("copy", "Copy", "c", .cmd(.command)),
        k("paste", "Paste", "v", .cmd(.command)), k("selectAll", "Select All", "a", .cmd(.command), windows),
        k("deselectAll", "Deselect All", "a", .cmd([.command, .shift]), windows),
        k("rename", "Rename Window\u{2026}", "n", .hot, windows), k("colour", "Colour"),
        // View
        k("goto", "Go to Window\u{2026}", "k", .hot, jump), k("scenes", "Scenes\u{2026}", "j", .hot, move),
        k("back", "Back", "[", .hot, jump),
        k("forward", "Forward", "]", .hot, jump), k("all", "All Windows", "\t", .cmd(.option), move),
        k("zoomIn", "Zoom In", "=", .cmd(.command), move), k("zoomOut", "Zoom Out", "-", .cmd(.command), move),
        k("fit", "Fit This Window", "0", .cmd(.command), move), k("focus", "Focus This Window", "\r", .hot, move),
        k("splitFocus", "Split-View Focus", "d", .hot, move), k("swapSplit", "Swap Split Windows", "x", .hot, move),
        k("zen", "Zen Mode", "z", .hot, move),
        k("grid", "Show Grid", "'", .cmd(.command), move),
        k("snap", "Snap to Grid", "'", .cmd([.command, .shift]), arrange),
        k("guides", "Alignment Guides", ";", .cmd(.command), arrange),
        k("goVideo", "Go to Playing Video", "v", .hot, jump), k("playVideo", "Play or Pause Video", "y", .hot, jump),
        k("miniVideo", "Show in Corner", "c", .hot, jump), k("meter", "Show Frame Rate"),
        k("fullScreen", "Enter Full Screen", "f", .cmd([.control, .command]), app),
        // Arrange (ids layout.<Layout.rawValue>)
        k("layout.grid", "Grid", "g", .hot, arrange), k("layout.profile", "By Profile", "p", .hot, arrange),
        k("layout.around", "Around This Window", "f", .hot, arrange),
        k("layout.recent", "By Last Use", "t", .hot, arrange), k("layout.fill", "Fill Screen", "r", .hot, arrange),
        k("lock", "Lock Layout", "l", .hot, arrange), k("fan", "Fan Out Stack", "s", .hot, stacks),
        k("stackPicks", "Stack Selected Windows", "m", .hot, stacks), k("stackWith", Strip.stackWith),
        k("unstack", "Unstack", "u", .hot, stacks), k("applyRules", "Apply Smart Rules"),
        // Window, Help
        k("minimize", "Minimize", "m", .cmd(.command), app), k("zoom", "Zoom"),
        k("moveOut", Strip.moveOut(1), "o", .hot, windows), k("bringBack", Strip.bringBack(1), "b", .hot, windows),
        // the hot key: it works also in a tile, where Command-? is Chrome's Help
        k("shortcuts", "Keyboard Shortcuts", "/", .hot, app),
        // Sheet only: keys with no menu item of their own, and the gestures
        k("number", "Window 1 to 9", "1\u{2013}9", .hot, jump), k("nearest", "Nearest Window", "Arrows", .hot, jump),
        k("last", "Last Window", "`", .hot, jump),
        g("g.scroll", "Pan", "Scroll, Option-drag", "arrow.up.and.down.and.arrow.left.and.right", move),
        g("g.pinch", "Zoom", "Pinch", "hand.pinch", move),
        g("g.tap4", "Fit Window or All", "Four-finger tap", "hand.tap", move),
        // smartMagnify: on a window, fit it; on the canvas, all windows
        g("g.smart", "Smart Zoom", "Two-finger double-tap", "hand.tap", move),
        g("g.name", "Go to a Window", "Click name", "cursorarrow.click", jump),
        g("g.push", "Toolbar in Focus", "Bottom edge", "dock.arrow.up.rectangle", windows),
        g("g.top", "Title in Focus", "Top edge", "menubar.arrow.up.rectangle", windows),
        g("g.click", "Work in a Window", "Click window", "cursorarrow.click", windows),
        g("g.canvas", "New Window Here", "Double-click", "cursorarrow.click.2", windows),
        g("g.select", "Select a Window", "Command-click", "cursorarrow.click", windows),
        g("g.box", "Select Several", "Drag canvas", "rectangle.dashed", windows),
        g("g.closeAll", "Close Selected", "\u{2318}\u{232B}", "xmark", windows),
        g("g.rename", "Rename", "Double-click name", "cursorarrow.click.2", windows),
        g("g.drag", "Move Window", "Drag name", "hand.draw", arrange),
        g("g.free", "No Snapping", "Command-drag", "command", arrange),
        g("g.stack", "Stack", "Drag onto another", "square.stack", stacks),
        g("g.tear", "Tear Off", "Option-drag name", "option", stacks),
    ]
    static func key(_ id: String) -> Key { keys.first { $0.id == id }! }  // selfCheck lists every id the code asks for

    /// The key as a cap: "⌃⌥K", "⇧⌘N", "⌥Tab". Modifiers in Apple's order. A gesture: how you do it.
    static func cap(_ k: Key, command: Bool = Settings.shared.withCommand) -> String {
        let key = k.key == "\t" ? "Tab" : k.key == "\r" ? "\u{21A9}" : k.key.count == 1 ? k.key.uppercased() : k.key
        switch k.mods {
        case .hot: return (command ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}") + key
        case .cmd(let f):
            return [
                (NSEvent.ModifierFlags.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"),
                (.command, "\u{2318}"),
            ].filter { f.contains($0.0) }.map(\.1).joined() + key
        case .none: return k.key
        }
    }
    /// The jump key of window n (1 to 9), as its name strip and the switcher show it.
    static func jumpCap(_ n: Int) -> String {
        cap(Key(id: "", title: "", key: "\(n)", mods: .hot, group: nil, symbol: nil))
    }
    static func mask(_ k: Key) -> NSEvent.ModifierFlags {
        switch k.mods {
        case .hot: return Settings.shared.withCommand ? [.control, .option, .command] : [.control, .option]
        case .cmd(let f): return f
        case .none: return []
        }
    }
    /// A menu item from the table: its title, key and modifiers. representedObject = its id, so a change of
    /// Settings > Shortcuts can find the hot-key items.
    static func menuItem(_ id: String, _ action: Selector?) -> NSMenuItem {
        let c = key(id)
        let i = NSMenuItem(title: c.title, action: action, keyEquivalent: c.mods.isNone ? "" : c.key)
        i.keyEquivalentModifierMask = mask(c)
        i.representedObject = id
        i.image = icon(id)
        return i
    }
    /// The menus' icons: SF Symbols, one per command, the toolbar's and the strip's own where they have one.
    static let icons = [
        "newWindow": "plus", "newIncognito": "eyeglasses", "profile": "person.crop.circle", "closeWindow": "xmark",
        "moveOut": "arrow.up.forward.square", "bringBack": "arrow.down.backward.square", "rename": "pencil",
        "size": "macbook.and.iphone", "colour": "paintpalette",
        "arrange": "wand.and.rays", "stack": "square.stack", "stackWith": "square.stack",
        "unstack": "square.3.layers.3d.down.right.slash", "fan": "rectangle.on.rectangle.angled",
        "lock": "lock", "unlock": "lock.open", "lock.view": "hand.draw", "lock.pan": "hand.draw",
        "lock.zoom": "magnifyingglass", "lock.positions": "macwindow",
        "lock.sizes": "arrow.up.left.and.arrow.down.right", "lock.arrange": "wand.and.rays", "eqLook": "waveform",
        "scenes": "rectangle.stack", "splitFocus": "rectangle.split.2x1", "swapSplit": "arrow.left.arrow.right",
        "pinLive": "bolt.circle.fill", "zen": "eye.slash",
        "eqSmall": "chart.bar", "goto": "magnifyingglass", "all": "rectangle.3.group", "shortcuts": "keyboard",
        "settings": "gearshape", "update": "arrow.down.circle", "meter": "speedometer", "miniVideo": "pip",
        "copyLink": "link", "share": "square.and.arrow.up", "reopen": "arrow.uturn.backward",
        "fit": "rectangle.center.inset.filled", "focus": "arrow.up.left.and.arrow.down.right",
        "exitFocus": "arrow.down.right.and.arrow.up.left", "selectAll": "checkmark.circle", "deselectAll": "circle",
        "stackPicks": "square.stack", "more": "ellipsis", "map": "map",
        "playVideo": "playpause", "videoPlay": "play", "videoPause": "pause", "goVideo": "pip.exit",
        "videoSize": "arrow.up.left.and.arrow.down.right", "back": "chevron.left", "forward": "chevron.right",
        "zoomIn": "plus.magnifyingglass", "zoomOut": "minus.magnifyingglass", "grid": "grid",
        "snap": "squareshape.split.3x3", "guides": "ruler",
        "layout.grid": "square.grid.2x2", "layout.profile": "person.2", "layout.around": "dot.scope",
        "layout.recent": "clock", "layout.fill": "inset.filled.rectangle",
        "size.0": "desktopcomputer", "size.1": "laptopcomputer", "size.2": "ipad", "size.3": "iphone",
        "size.custom": "slider.horizontal.3", "size.reset": "arrow.counterclockwise",
    ]
    static func icon(_ id: String) -> NSImage? {
        icons[id].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }  // the title says it: nothing more for VoiceOver

    enum Menu {
        static let app = "Chukki", file = "File", edit = "Edit", view = "View", arrange = "Arrange", window = "Window",
            help = "Help", colour = "Colour", video = "Playing Video"
    }
    /// Right-click on empty canvas.
    enum Canvas { static let newHere = "New Window Here", arrange = "Arrange", label = "Canvas of Chrome windows" }
    /// Tooltips (500 ms): the name, then the key when there is one.
    enum Tip {
        static let lock = "Lock layout", unlock = "Unlock layout", newWindow = "New window", all = "All windows",
            arrange = "Arrange", goTo = "Go to a window", shortcuts = "Keyboard shortcuts", settings = "Settings",
            close = "Close window", exitFocus = "Exit focus", exitFocusTitle = "Exit Focus", fitAll = "Fit all windows",
            share = "Share", closeSelected = "Close", deselect = "Deselect all",
            zen = "Zen mode", exitZen = "Show controls", more = "More", tileMore = "Window actions",
            nowPlaying = "Play or pause"
    }
    static func tip(_ name: String, _ id: String?) -> String { id.map { "\(name)  \(cap(key($0)))" } ?? name }

    /// The new-window menu (double-click the canvas, the plus button): one line per Chrome profile.
    enum NewWindow {
        static func line(_ profile: String, incognito: Bool) -> String {
            (incognito ? "New Incognito Window" : "New Window") + (profile.isEmpty ? "" : ": " + profile)
        }
    }
    /// The name strip of a tile: its menu, the field that renames it, and what it says while it waits.
    enum Strip {
        static let rename = "Rename\u{2026}", colour = "Colour", stackWith = "Stack With", unstack = "Unstack",
            stack = "Stack", noWindow = "No Window", incognito = "Incognito"
        static func close(_ n: Int) -> String { n == 1 ? "Close Window" : "Close \(n) Windows" }
        static func moveOut(_ n: Int) -> String { n == 1 ? "Move Out of Chukki" : "Move \(n) Windows Out of Chukki" }
        static func bringBackNamed(_ s: String) -> String {
            "Bring Back \u{201C}\(s.count > 40 ? s.prefix(40) + "\u{2026}" : s)\u{201D}"
        }
        static let isOut = "On your desktop", bringIt = "Bring it back", comingBack = "Coming back\u{2026}",
            stillComing = "Still waiting for its app\u{2026}"
        static func bringBack(_ n: Int) -> String { n == 1 ? "Bring Back Window" : "Bring Back \(n) Windows" }
        static let share = "Share\u{2026}"
        static func copyLink(_ n: Int) -> String { n == 1 ? "Copy Link" : "Copy \(n) Links" }
        static func selected(_ n: Int) -> String { "\(Map.count(n)) selected" }
        static let renamePlaceholder = "Leave empty to use the page's title", renameLabel = "Window name",
            closeMark = "Close window", stackMark = "Stack"
        static func showAll(_ n: Int) -> String { "Show all \(n)" }
        static var nearMark: String { Copy.tip("Fit this window", "fit") }
        // the menu item's key, as the toolbar's tooltips show theirs
        static var focusMark: String { Copy.tip("Focus this window", "focus") }
        // a tooltip names the control; the menu lists the sizes
        static let sizeMark = "Window size", audio = "Playing audio", recording = "Using the camera or microphone"
        static let renameTip = "Double-click to rename", sizes = "Window Size", resetScale = "Reset Scale",
            custom = "Custom\u{2026}"
        /// The pill's tooltip: the whole name (the pill can cut it), then how to rename. The key cap's: the
        /// window and its whole key, as the cap shows the digit only.
        static func pillTip(_ name: String) -> String { "\(name)\n\(renameTip)" }
        static func keyTip(_ n: Int) -> String { "Go to window \(n)  \(Copy.jumpCap(n))" }
        // Window Size (Sizes.swift): the presets, the Custom… alert and its toast. × as the menu shows the sizes.
        static let desktop = "Desktop", laptop = "Laptop", tablet = "Tablet", mobile = "Mobile", resize = "Resize",
            cancel = "Cancel"
        static let customTitle = "Custom Window Size",
            customHint =
                "Width \u{00D7} height in points, for example 1024 \u{00D7} 768. Chrome won't go below its smallest size."
        static let badSize = "Enter a width and height of 200 or more, for example 1024 \u{00D7} 768."
        static func fallback(_ n: Int) -> String { "Window \(n)" }
        // the strip's one separator, as in baseName
        static func newWindow(_ who: String?) -> String { "New window" + (who.map { " \u{00B7} " + $0 } ?? "") }
        static func opening(_ browser: String) -> String { "Opening a new window in \(browser)\u{2026}" }
        static let opening = "Opening a new window in Chrome\u{2026}",
            slow = "Chrome is slow to answer. Still waiting.", notFound = "No longer open in Chrome"
        static let closeAsked = "Chrome is asking before it closes this window."
        static let fullScreen = "Full screen in Chrome. Leave full screen there to see it here."
        static let paused = "Not updating. Click to make it live.",
            minimized = "Minimized in Chrome. Click to bring it back.",
            saver = "Saving power. New picture every 30 seconds.\nClick the window to make it live.",
            pinTip = "Always Live — click to unpin",
            audioPinTip = "Playing audio · Always Live",
            stopLive = "Stop Keeping Live",
            needMoreLive = "Keep Live (needs 2+ Live Windows)"
        static func keepLive(_ used: Int, _ cap: Int) -> String { "Keep Live (\(used)/\(cap))" }
    }
    /// Toasts: above the toolbar, 6 s (10 s with a button), newest wins (DESIGN.md section 9). What happened,
    /// then what to do. The layout lock (Lock.swift): its menu's lines, the toast when a part holds, and the
    /// one line of help the first lock shows.
    enum LockText {
        static let menu = "Lock", lockAll = "Lock All", unlockAll = "Unlock All", unlock = "Unlock"
        static let firstTime =
            "Layout locked. Pages still scroll and click, and tapping still focuses windows; the lock's arrow picks what stays."
        static func name(_ p: Lock) -> String {
            if p == .pan { return "Pan" }
            if p == .zoom { return "Zoom" }
            if p == .view { return "Pan and Zoom" }
            return p == .positions ? "Window Positions" : p == .sizes ? "Window Sizes" : "Arrange and Stack"
        }
        static func held(_ p: Lock) -> String {
            if p == .pan { return "Pan is locked." }
            if p == .zoom { return "Zoom is locked." }
            if p == .view { return "Pan and zoom are locked." }
            return p == .positions
                ? "Window positions are locked."
                : p == .sizes ? "Window sizes are locked." : "Arrange and stack are locked."
        }
    }
    enum Toast {
        static func notOpened(_ browser: String) -> String { "\(browser) didn't open a new window." }
        static let notOpened = "Chrome didn't open a new window.", tryAgain = "Try Again", dismiss = "Dismiss"
        static let noKeyboard = "Keys did not reach that window. Click it once."
        static let stillOpening = "That window is still opening. Try again in a moment."
        static let pageStays = "Chrome is still in full screen. Exit full screen in that window, then try again."
        static let
            protected = "This video looks protected. macOS shows it black here, but it plays in a normal window.",
            moveOut = "Move Out"
        static let nothingClosed = "Chrome has nothing to reopen."
        static let noLink = "No link here. The page has no address."
        static func copied(_ n: Int) -> String { n == 1 ? "Link copied." : "\(n) links copied." }
        static var focusMode: String {
            "\(cap(key("focus"))) leaves focus. The top edge shows the title, the bottom edge the toolbar and map."
        }
        static let notReady = "Chukki is still getting ready. Try again in a moment."
        static let chromeDidntStart = "Chrome didn't start. Check that Google Chrome is in Applications."
        // 588 pt wide, clear of the map at 860 wide.
        static let captureDown = "Windows stopped updating. Check Screen Recording, or log out and back in."
        static let stageManager = "Stage Manager is on. It takes Chrome's windows away from here.", turnOff = "Turn Off"
        static let held = "Screen sharing stopped. Click any window to start it again."
        static let stage60 = "Windows update at half speed here until Chukki restarts.", restart = "Restart"
        /// STRESS IN20: Command-Q with the pointer in a window would quit Chrome and every window on the canvas.
        /// command: the keys already have Command, so Settings has no other way to offer.
        static func keysTaken(_ n: Int, command: Bool) -> String {
            "Another app uses \(n) of Chukki's keys."
                + (command
                    ? " Quit that app or change its shortcuts." : " Choose \u{2303}\u{2325}\u{2318} in Shortcuts.")
        }
    }
    enum Update {
        static let daily = "Check for updates every day",
            dailyNote = "Asks GitHub for the newest version. No telemetry: nothing about you or your windows is sent."
        static let check = "Check for Updates", checking = "Checking\u{2026}", newest = "This is the newest version.",
            noAnswer = "GitHub did not answer. Try again later."
        static func out(_ v: String) -> String { "Chukki \(v) is out." }
        static func to(_ v: String) -> String { "Update to \(v)" }
        static func done(_ v: String) -> String { "Updated. This is Chukki \(v)." }
        static let update = "Update", updating = "Updating\u{2026}",
            note = "Chukki closes, updates and opens again. It takes about 20 seconds.",
            ownBuild = "This copy was built from source. After the update, macOS asks for both permissions again."
        static let failed = "The update was not installed. You can get it from GitHub.", get = "Open GitHub"
    }
    /// The coach line above the toolbar, until your first click into a window and your first jump.
    static func coach() -> String { "Click a window to work in it. \(cap(key("goto"))) finds any window." }
    /// App states (DESIGN.md section 9). A title (the one fact), a body (what it means), a button (the way forward).
    enum State {
        static let firstRun = "Your Chrome windows, on one canvas.",
            firstRunBody = "Two permissions, both in System Settings. No account, no telemetry.",
            screenRow = "Screen Recording shows your windows live.",
            accessRow = "Accessibility lets you click and type in them."
        static let openPrivacy = "Open System Settings", granted = "Allowed", done = "Done"
        static let reopenTitle = "Screen Recording is allowed.",
            reopenBody = "Chukki shows your windows live after it reopens.", reopen = "Reopen Chukki"
        static let noChromeTitle = "Chrome isn't open.", noChromeBody = "Your windows appear here when it starts.",
            openChrome = "Open Chrome"
        static let lateTitle = "Chrome didn't start.", lateBody = "Check that Google Chrome is in Applications."
        static let notInstalled = "Google Chrome isn't installed.", getChrome = "Get Chrome"
        static let noDisplayTitle = "Chukki couldn't start.",
            noDisplayBody = "Your windows are safe in Chrome. Reopen to try again."
        static let emptyTitle = "No Chrome windows yet.", emptyBody = "Double-click anywhere to open one.",
            newWindow = "New Window"
    }
    enum Switcher {
        static let placeholder = "Search windows or tabs"
        // over 7 windows: the pick's place in the list, as there are more than show
        static func position(_ i: Int, _ n: Int) -> String { "\(i) of \(n)" }
        static func noMatch(_ q: String) -> String { "No window matches \u{201C}\(q)\u{201D}." }
    }
    enum Sheet { static let title = "Keyboard Shortcuts" }
    /// The frame-rate box (Meter.swift): new pictures in the last second at each step; the lowest of the last
    /// 10 moving seconds; the longest wait for a new one; from Chrome to your screen.
    enum Meter {
        static let tip =
            "New pictures a second: drawn by Chrome, put on the canvas, shown by your display.\nLow: the fewest in 10 s. Gap: the longest wait for a new one. Delay: from Chrome to your screen."
        static let chrome = "Chrome", canvas = "Canvas", display = "Display", low = "Low", gap = "Gap", delay = "Delay"
    }
    enum Map {
        static func count(_ n: Int) -> String { n == 1 ? "1 window" : "\(n) windows" }
        static let label = "Map"
    }
    /// VoiceOver: a window on the canvas is a button whose kind is read as "window"; press goes there.
    enum A11y {
        static let window = "window"
        static func stack(_ label: String, _ n: Int) -> String { "\(label), stack of \(n)" }
    }  // the count is the badge's on screen
    /// The Settings window (DESIGN.md section 7).
    /// The playing bar (PlayBar.swift).
    enum Play {
        static let back = "Previous", next = "Next", open = "Expand", fold = "Expand or Collapse",
            deaf = "It can only be paused on its own page", ahead = "Forward 10 seconds", behind = "Back 10 seconds"
        static func label(_ title: String, _ by: String) -> String {
            "Playing: " + [title, by].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }
    enum Mini {
        static let close = "Hide Video", share = "Share", go = "Go to Window", play = "Play", pause = "Pause",
            size = "Size", small = "Small", medium = "Medium", large = "Large", move = "Drag to move"
        static func label(_ title: String) -> String { "Playing video: \(title)" }
    }
    enum Pref {
        static let appearance = "Appearance", canvas = "Canvas", music = "Music", shortcuts = "Shortcuts",
            general = "General"  // 5 panes
        static let playBar = "Show what plays",
            playNote = "A small bar in the bottom-right corner while music or a video plays.",
            equalizer = "Equalizer",
            eqNote = "Moves with the real sound. Still while animations are off or Low Power Mode is on.",
            eqLook = "In the open card", eqSmall = "In the small bar", eqColours = "Colours",
            musicSettings = "Music Settings\u{2026}"
        static let reset = "Reset", gridNone = "Void has no grid.", rippleNone = "Needs a grid: choose Dots or Lines.",
            rippleLight = "In Halftone a click moves the light."
        static let snapping = "Snapping", map = "Map and video", newWindows = "New windows", performance = "Performance"
        static let theme = "Theme", cell = "Cell size", gradient = "Gradient", angle = "Angle", grid = "Grid",
            depth = "Depth effect", ripple = "Ripple on click", motion = "Animations",
            motionNote = "Off: everything changes at once.", motionSystem = "Off: Reduce Motion is on in macOS.",
            depthCalm = "Off while animations are off."
        static let glassFallback =
            "Glass shows Graphite: Chukki could not take a picture of your desktop. Pick Glass again to retry, or switch desktops and come back."
        static func colour(_ i: Int) -> String { "Colour \(i)" }
        static func themeLabel(_ name: String) -> String { "\(name) theme" }
        static let snap = "Snap to grid", guides = "Alignment guides", video = "Show a playing video in the corner",
            videoNote = "When its window is out of view. Drag it to another corner, pinch to size it.",
            newWith = "Profile for new windows", askEachTime = "Ask each time",
            newWithNote = "Ask each time opens the multi-browser launcher.",
            fullScreen = "Show the canvas in full screen"
        static let haptics = "Haptic feedback",
            hapticsNote =
                "Taps you feel on the trackpad. Snaps: guides, sizes and limits only. All: buttons, switches, views and stacks too.",
            feels = ["All", "Snaps", "Off"]  // in the order of Settings.feels
        static let clicks = "Clicks", clickFocus = "A click opens the window in focus",
            clickFocusNote =
                "Off: a click works in the page and the view stays. On: it works in the page too, and the window fills the screen."
        static let mapOpen = "Keep the map open", mapNote = "Off: it is small until you point at it.",
            showMap = "Show minimap", showMapNote = "Shows the bird's-eye view in the top-right corner.",
            focusBackdrop = "Focus backdrop",
            focusBackdropNote = "Softens neighboring windows when a narrow window is zoomed in.",
            focusBackdrops = ["Soft blur", "Dim", "Canvas"],
            clock = "Clock when you zoom out", toolbarPlace = "Toolbar position",
            toolbarPlaceNote = "Top Center stays clear of both the macOS Dock and vertical tabs.",
            toolbarPlaces = ["Top Center", "Bottom Left"],
            browsers = "Browsers",
            browsersNote = "Choose which installed browsers share your canvas and appear in the + launcher.",
            browsersKeepOne = "Keep at least one browser enabled.",
            enableAll = "Enable All",
            browserEngines = "Browser engines",
            browserEnginesNote = "Chrome, Brave, Edge, Dia, Safari, Safari TP and Firefox share the same canvas.",
            browserEngineLabels = ["Chromium", "+ Safari", "All"],
            extBridge = "Browser extension bridge",
            extBridgeNote = "Optional local socket for instant tab list, URLs and audio with zero Accessibility cost.",
            extInstall = "Install Native Host", extReveal = "Show Extension Folder",
            extInstalled = "Native host manifest installed.",
            switcherTabs = "Include open tabs in Switcher",
            switcherTabsNote = "Search across browser tabs and jump straight to the matching tab.",
            switcherScope = "Default Switcher scope",
            switcherScopes = ["All", "Windows", "Tabs"],
            smartRules = "Smart rules",
            autoStackMedia = "Auto-stack music & media",
            autoStackDomain = "Auto-stack by domain",
            autoColorProfile = "Auto-colour by profile",
            applyRulesNow = "Apply Now"
        // in the order of Settings.mods
        static let keysUse = "Shortcut keys use", mods = ["Control-Option", "Control-Option-Command (for VoiceOver)"]
        static let live = "Live windows",
            liveNote = "How many update all the time. The others get a new picture now and then. Fewer use less memory."
        // in the order of Settings.everies
        static let every = "New picture for the others", everies = ["15 seconds", "30 seconds", "1 minute"]
        static let saver = "Save battery", saverNote = "On battery, windows you are not using update at half speed.",
            login = "Open at login"
        static let loginApproval = "To open at login, allow Chukki in System Settings > General > Login Items."
        static let about = "About", version = "Version", checkPermissions = "Check Permissions"
        static var versionNumber: String {
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development build"
        }
        static var buildID: String? {
            guard let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !b.isEmpty, b != versionNumber
            else { return nil }
            return b
        }
        static var versionDisplay: String {
            buildID.map { "\(versionNumber) (\($0))" } ?? versionNumber
        }
    }
}

extension Copy.Mods {
    var isNone: Bool {
        if case .none = self { return true }
        return false
    }
}

extension NSMenu {
    /// macOS 27 hides the pictures of menu items unless each one asks. The menu bar keeps the Mac's own way.
    var withIcons: NSMenu {
        if #available(macOS 27, *) {
            for i in items {
                i.preferredImageVisibility = .visible
                _ = i.submenu?.withIcons
            }
        }
        return self
    }
}
