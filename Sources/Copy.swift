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
        k("splitFocus", "Open Split", "d", .hot, move), k("swapSplit", "Swap Sides", "x", .hot, move),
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
        k("splitWith", Strip.splitWith), k("swapWith", Strip.swapWith),
        k("unstack", "Unstack", "u", .hot, stacks), k("takeOut", Strip.takeOut), k("applyRules", "Apply Smart Rules"),
        // Window, Help
        k("minimize", "Minimize", "m", .cmd(.command), app), k("zoom", "Zoom"),
        k("conceal", Strip.conceal, "h", .hot, windows),
        k("moveOut", Strip.moveOut(1), "o", .hot, windows), k("bringBack", Strip.bringBack(1), "b", .hot, windows),
        // the hot key: it works also in a tile, where Command-? is Chrome's Help
        k("shortcuts", "Keyboard Shortcuts", "/", .hot, app),
        k("tour", "Interactive Tour\u{2026}"),
        k("reportIssue", "Report Issue\u{2026}"),
        // Sheet only: keys with no menu item of their own, and the gestures
        k("number", "Window 1 to 9", "1\u{2013}9", .hot, jump), k("nearest", "Nearest Window", "Arrows", .hot, jump),
        k("last", "Last Window", "`", .hot, jump),
        g("g.scroll", "Pan", "Scroll, Option-drag", "arrow.up.and.down.and.arrow.left.and.right", move),
        g("g.pinch", "Zoom", "Pinch", "hand.pinch", move),
        g("g.tap4", "Fit Window or All", "Four-finger tap", "hand.tap", move),
        // smartMagnify: on a window, fit it; on the canvas, all windows
        g("g.smart", "Smart Zoom", "Two-finger double-tap", "hand.tap", move),
        g("g.name", "Go to a Window", "Click name", "cursorarrow.click", jump),
        g("g.top", "Title in Focus", "Top edge", "menubar.arrow.up.rectangle", windows),
        g("g.click", "Work in a Window", "Click window", "cursorarrow.click", windows),
        g("g.canvas", "New Window Here", "Double-click", "cursorarrow.click.2", windows),
        g("g.select", "Select a Window", "Command-click", "cursorarrow.click", windows),
        g("g.box", "Select Several", "Drag canvas", "rectangle.dashed", windows),
        g("g.closeAll", "Close Selected", "\u{2318}\u{232B}", "xmark", windows),
        g("g.rename", "Rename", "Double-click name", "cursorarrow.click.2", windows),
        g("g.drag", "Move Window", "Drag name", "hand.draw", arrange),
        g("g.free", "No Snapping", "Command-drag", "command", arrange),
        g("g.stack", "Stack, Split, Swap", "Drag onto another", "square.stack", stacks),
        g("g.tear", "Tear Off", "Option-drag name", "option", stacks),
    ]
    static func key(_ id: String) -> Key { keys.first { $0.id == id }! }  // selfCheck lists every id the code asks for

    /// The key as a cap: "⌃⌥K", "⇧⌘N", "⌥Tab". Modifiers in Apple's order. A gesture: how you do it.
    static func cap(_ k: Key, command: Bool = Settings.shared.withCommand || isVoiceOverEnabledCached()) -> String {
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
        case .hot:
            return (Settings.shared.withCommand || isVoiceOverEnabledCached())
                ? [.control, .option, .command] : [.control, .option]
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
        "swapWith": "rectangle.2.swap", "splitWith": "rectangle.split.2x1",
        "unstack": "square.3.layers.3d.down.right.slash", "takeOut": "rectangle.portrait.and.arrow.right",
        "fan": "rectangle.on.rectangle.angled",
        "lock": "lock", "unlock": "lock.open", "lock.view": "hand.draw", "lock.pan": "hand.draw",
        "lock.zoom": "arrow.up.left.and.down.right.magnifyingglass", "lock.positions": "macwindow",
        "lock.sizes": "aspectratio", "lock.arrange": "wand.and.rays", "eqLook": "waveform",
        "scenes": "bookmark", "splitFocus": "rectangle.split.2x1.fill", "swapSplit": "arrow.left.arrow.right",
        "pinLive": "bolt.circle.fill", "zen": "eye.slash", "conceal": "eye.slash.fill", "reveal": "eye.fill",
        "eqSmall": "chart.bar", "goto": "magnifyingglass", "all": "rectangle.3.group", "shortcuts": "keyboard",
        "settings": "gearshape", "update": "arrow.down.circle", "meter": "speedometer", "miniVideo": "pip",
        "copyLink": "link", "share": "square.and.arrow.up", "reopen": "arrow.uturn.backward",
        "fit": "rectangle.center.inset.filled", "focus": "arrow.up.left.and.arrow.down.right",
        "exitFocus": "arrow.down.right.and.arrow.up.left", "selectAll": "checkmark.circle", "deselectAll": "circle",
        "stackPicks": "square.stack", "more": "ellipsis", "map": "map",
        "playVideo": "playpause", "videoPlay": "play", "videoPause": "pause", "goVideo": "pip.exit",
        "videoSize": "aspectratio", "back": "chevron.left", "forward": "chevron.right",
        "zoomIn": "plus.magnifyingglass", "zoomOut": "minus.magnifyingglass", "grid": "grid",
        "snap": "squareshape.split.3x3", "guides": "ruler",
        "layout.grid": "square.grid.2x2", "layout.profile": "person.2", "layout.around": "dot.scope",
        "layout.recent": "clock", "layout.fill": "inset.filled.rectangle",
        "size.0": "desktopcomputer", "size.1": "laptopcomputer", "size.2": "ipad", "size.3": "iphone",
        "size.custom": "slider.horizontal.3", "size.reset": "arrow.counterclockwise",
        "reportIssue": "ladybug",
    ]
    static func icon(_ id: String) -> NSImage? {
        icons[id].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }  // the title says it: nothing more for VoiceOver

    enum Menu {
        static let app = "Chukki", file = "File", edit = "Edit", view = "View", arrange = "Arrange", window = "Window",
            help = "Help", colour = "Colour", video = "Playing Video"
    }
    /// Right-click on empty canvas.
    enum Canvas { static let newHere = "New Window Here", arrange = "Arrange", label = "Canvas of browser windows" }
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

    /// The new-window menu (double-click the canvas, the plus button): one line per browser profile.
    /// The name strip of a window: its menu, the field that renames it, and what it says while it waits.
    enum Strip {
        static let rename = "Rename\u{2026}", colour = "Colour", stackWith = "Stack With", unstack = "Unstack",
            stack = "Stack", swap = "Swap", swapWith = "Swap With", split = "Split", splitWith = "Split With",
            openSplit = "Open split", separate = "Separate", takeOut = "Take Out of Stack", wholeStack = "Whole Stack",
            bothHalves = "Both Windows", leaveSplit = "Leave Split",
            noWindow = "No Window", incognito = "Incognito"
        static func close(_ n: Int) -> String { n == 1 ? "Close Window" : "Close \(n) Windows" }
        static func moveOut(_ n: Int) -> String { n == 1 ? "Move Out of Chukki" : "Move \(n) Windows Out of Chukki" }
        static func bringBackNamed(_ s: String) -> String {
            "Bring Back \"\(s.count > 40 ? s.prefix(40) + "\u{2026}" : s)\""
        }
        static let isOut = "On your desktop", bringIt = "Bring it back", leaveIt = "Leave it on the desktop",
            comingBack = "Coming back\u{2026}",
            stillComing = "Still waiting for its app\u{2026}"
        static func bringBack(_ n: Int) -> String { n == 1 ? "Bring Back Window" : "Bring Back \(n) Windows" }
        static let conceal = "Hide Contents", reveal = "Show Contents", hidden = "Hidden",
            clickToShow = "Click to show", hiddenTitle = "Hidden window"
        static func hideTip(_ on: Bool) -> String { Copy.tip(on ? "Show contents" : "Hide contents", "conceal") }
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
        static let audio = "Playing audio", recording = "Using the camera or microphone"
        static let renameTip = "Double-click to rename", sizes = "Window Size", resetScale = "Reset Scale",
            custom = "Custom\u{2026}"
        static func keyTip(_ n: Int) -> String { "Go to window \(n)  \(Copy.jumpCap(n))" }
        // Window Size (Sizes.swift): the presets, the Custom… alert and its toast. × as the menu shows the sizes.
        static let desktop = "Desktop", laptop = "Laptop", tablet = "Tablet", mobile = "Mobile", resize = "Resize",
            cancel = "Cancel"
        static let customTitle = "Custom Window Size",
            customHint =
                "Width \u{00D7} height in points, such as 1024 \u{00D7} 768. Browsers stop at their minimum width."
        static let badSize = "Enter a width and height of 200 or more, such as 1024 \u{00D7} 768."
        static func fallback(_ n: Int) -> String { "Window \(n)" }
        // the strip's one separator, as in baseName
        static func newWindow(_ who: String?) -> String { "New window" + (who.map { " \u{00B7} " + $0 } ?? "") }
        static func opening(_ browser: String) -> String { "Opening a new window in \(browser)\u{2026}" }
        static func slow(_ browser: String) -> String { "\(browser) is slow to answer. Still waiting." }
        static let notFound = "No longer open"
        static let preparing = "Preparing window\u{2026}"
        static let closeAsked = "The browser is asking before it closes this window."
        static let fullScreen = "Full screen in browser. Exit full screen there to see it here."
        static let paused = "Not updating. Click to make it live.",
            minimized = "Minimized in browser. Click to bring it back.",
            saver = "Saving power. Click the window to make it live.",
            pinTip = "Always Live. Click to unpin.",
            audioPinTip = "Playing audio \u{00B7} Always Live",
            stopLive = "Stop Keeping Live",
            needMoreLive = "Keep Live (needs 2+ Live Windows)"
        static func keepLive(_ used: Int, _ cap: Int) -> String { "Keep Live (\(used)/\(cap))" }
    }
    /// The line at the foot of the canvas while your windows come back (LaunchPill.swift).
    enum Launch {
        static func waking(_ n: Int) -> String { n == 1 ? "Waking your window" : "Waking your windows" }
        static func count(_ n: Int, _ of: Int) -> String { "\(n) of \(of)" }
        static let ready = "Your windows are live."
    }
    /// Dismissible first-run help pill shown in the launch pill's slot once windows are live.
    enum FirstRunHint {
        static let prompt = "Click a window to use it."
        static let tour = "Tour"
        static let shortcuts = "Shortcuts"
        static let browsers = "Browsers"
        static let dismiss = "Dismiss help"
        static let label = "Getting started"
    }
    /// Single-card installed browser picker opened from the first-run help pill and Settings > General.
    enum BrowserPicker {
        static let title = "Choose Browsers"
        static let subtitle = "Pick which browsers share your canvas."
        static let keepOne = "Keep at least one browser enabled."
        static let empty = "No supported browsers found in Applications."
        static let done = "Done"
    }
    /// Toasts: above the toolbar, 6 s (10 s with a button), newest wins (DESIGN.md section 9). What happened,
    /// then what to do. The layout lock (Lock.swift): its menu's lines, the toast when a part holds, and the
    /// one line of help the first lock shows.
    enum LockText {
        static let menu = "Lock", lockAll = "Lock All", unlockAll = "Unlock All", unlock = "Unlock"
        static let firstTime =
            "Layout locked. Pages still scroll and click, and tapping focuses windows. Use the arrow beside the lock to pick what stays."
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
        static func notOpened(_ browser: String) -> String {
            let trimmed = browser.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "Browser" {
                return "The browser didn't open a new window."
            }
            return "\(trimmed) didn't open a new window."
        }
        static let tryAgain = "Try Again", dismiss = "Dismiss"
        static let noKeyboard = "Keys didn't reach that window. Click it once."
        static let stillOpening = "That window is still opening. Try again in a moment."
        static let pageGrows = "Opening full screen\u{2026}"
        static let hideNotNow = "Exit full screen on that page first, then hide it."
        static let pageStays = "A browser window is still in full screen. Exit full screen there, then try again."
        static let
            protected = "Protected video shows black here. Move the window to your desktop to watch it.",
            moveOut = "Move Out"
        static let nothingClosed = "Nothing closed to reopen."
        static let noLink = "This page has no web address to copy."
        static func copied(_ n: Int) -> String { n == 1 ? "Link copied." : "\(n) links copied." }
        static var focusMode: String {
            "\(cap(key("focus"))) exits focus. Move to the top edge to show the title bar."
        }
        static let leftOut = "The window stays on your desktop. To bring it back, right-click Chukki in the Dock."
        static let splitNeedsWindows = "A split needs two open windows.",
            noSplit = "Point at a split to swap its sides."
        static let notReady = "Chukki is still starting up. Try again in a moment."
        static let chromeDidntStart = "Browser didn't start. Check that it's installed in Applications."
        // 588 pt wide, clear of the map at 860 wide.
        static let captureDown = "Windows stopped updating. Check Screen Recording, or log out and back in."
        static let stageManager = "Stage Manager is on and pulls windows off the canvas.", turnOff = "Turn Off"
        static let held = "Screen capture paused. Click any window to start it again."
        static let stage60 = "Windows update at 60 Hz until Chukki restarts.", restart = "Restart"
        /// STRESS IN20: Command-Q with the pointer in a window would quit the browser and every window on the canvas.
        /// command: the keys already have Command, so Settings has no other way to offer.
        static func keysTaken(_ n: Int, command: Bool) -> String {
            "Another app uses \(n) of Chukki's keys."
                + (command
                    ? " Quit that app or change its shortcuts." : " Choose \u{2303}\u{2325}\u{2318} in Shortcuts.")
        }
    }
    enum Update {
        static let daily = "Check for updates daily",
            dailyNote = "Checks GitHub Releases once a day. Nothing about you or your windows is sent."
        static let check = "Check for Updates", checking = "Checking\u{2026}", newest = "Chukki is up to date.",
            noAnswer = "Couldn't reach GitHub. Try again later."
        static func out(_ v: String) -> String { "Chukki \(v) is available." }
        static func to(_ v: String) -> String { "Update to \(v)" }
        static func done(_ v: String) -> String { "Updated to Chukki \(v)." }
        static let update = "Update", updating = "Updating\u{2026}",
            note = "Chukki closes, installs the update, and reopens in about 20 seconds.",
            ownBuild = "Built from source. After updating, macOS asks for both permissions again."
        static let failed = "Update failed to install. Download the release from GitHub.", get = "Open GitHub"
    }
    /// The coach line above the toolbar, until your first click into a window and your first jump.
    static func coach() -> String { "Click a window to work in it. \(cap(key("goto"))) finds any window or tab." }
    /// App states (DESIGN.md section 9). A title (the one fact), a body (what it means), a button (the way forward).
    enum State {
        static let firstRun = "Your browser windows, on one canvas.",
            firstRunBody = "Allow two permissions in System Settings. Everything stays on this Mac.",
            screenRow = "Screen Recording shows your windows live.",
            accessRow = "Accessibility lets you click and type in them."
        static let openPrivacy = "Open System Settings", granted = "Allowed", done = "Done"
        static let reopenTitle = "Screen Recording is allowed.",
            reopenBody = "Reopen Chukki to start showing your windows live.", reopen = "Reopen Chukki"
        static let noChromeTitle = "No browser is open.",
            noChromeBody = "Your windows appear here as soon as one starts.",
            openChrome = "Open Browser"
        static let lateTitle = "Browser didn't start.", lateBody = "Check that your browser is in Applications."
        static let notInstalled = "No supported browser found.", getChrome = "Get a Browser"
        static let noDisplayTitle = "Chukki couldn't start.",
            noDisplayBody = "Your windows are safe on your desktop. Reopen to try again."
        static let emptyTitle = "No windows on the canvas yet.", emptyBody = "Double-click anywhere to open one.",
            newWindow = "New Window", interactiveTour = "Interactive Tour"
    }
    enum Tour {
        static let skip = "Skip", back = "Back", next = "Continue", finish = "Start Using Chukki"
        static let ch1Title = "Four dots. One infinite desk.",
            ch1Body =
                "Chukki means four dots. Four fingertips on your trackpad gather every browser onto one canvas."
        static let ch2Title = "Four fingers to fly.",
            ch2Body =
                "Tap with four fingers or press Option-Tab to fly between the whole desk and one window."
        static let ch3Title = "Stack, split, and snap.",
            ch3Body =
                "Drag one window onto another to stack, split or swap them, or fan a stack open in place. The shortcuts work here too."
        static let ch4Title = "Every tab and song in reach.",
            ch4Body =
                "Find any open tab, control your music from the corner, and keep a playing video in view."
        static let ch5Title = "Tuned for your Mac.",
            ch5Body =
                "Pick a world, try trackpad and sound feedback, and start with every shortcut ready under Control-Option."
    }
    enum Switcher {
        static let placeholder = "Search windows or tabs"
        // over 7 windows: the pick's place in the list, as there are more than show
        static func position(_ i: Int, _ n: Int) -> String { "\(i) of \(n)" }
        static func noMatch(_ q: String) -> String { "No window matches \"\(q)\"." }
    }
    enum Sheet { static let title = "Keyboard Shortcuts" }
    /// The frame-rate box (Meter.swift): new pictures in the last second at each step; the lowest of the last
    /// 10 moving seconds; the longest wait for a new one; from the browser to your screen.
    enum Meter {
        static let tip =
            "Frames per second drawn by the browser, placed on the canvas, and shown on your display.\nLow is the 10-second minimum, Gap the longest wait, Delay the path to screen."
        static let chrome = "Chrome", canvas = "Canvas", display = "Display", low = "Low", gap = "Gap", delay = "Delay"
    }
    enum Map {
        static func count(_ n: Int) -> String { n == 1 ? "1 window" : "\(n) windows" }
        static let label = "Map"
    }
    /// The bar on the line of an open split (SplitFocus.swift).
    enum Split {
        static let ratio = "Change the widths"
        static var swap: String { Copy.tip("Swap sides", "swapSplit") }
        static var leave: String { Copy.tip("Leave split", "splitFocus") }
        static func eye(left: Bool, hidden: Bool) -> String {
            "\(hidden ? "Show" : "Hide") the \(left ? "left" : "right") window"
        }
    }
    /// VoiceOver: a window on the canvas is a button whose kind is read as "window"; press goes there.
    enum A11y {
        static let window = "window", conceal = "Hide or Show Contents"
        static func stack(_ label: String, _ n: Int) -> String { "\(label), stack of \(n)" }
        static func half(_ label: String, _ other: String) -> String { "\(label), split with \(other)" }
    }  // the count is the badge's on screen
    /// The Settings window (DESIGN.md section 7).
    /// The playing bar (PlayBar.swift).
    enum Play {
        static let back = "Previous", next = "Next", open = "Expand", fold = "Expand or Collapse",
            deaf = "Pause this track on its own page", ahead = "Forward 10 seconds", behind = "Back 10 seconds"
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
        static let playBar = "Show Now Playing bar",
            playNote = "Appears in the bottom-right corner whenever music or video plays.",
            equalizer = "Live equalizer",
            eqNote = "Moves with live audio. Pauses when animations are off or Low Power Mode is active.",
            eqLook = "Expanded card visualizer", eqSmall = "Compact bar visualizer", eqColours = "Colours",
            musicSettings = "Music Settings\u{2026}"
        static let reset = "Reset",
            rippleNone = "Turn on the Dots or Lines grid to see ripples."
        static let worldTuning = "Palette and spatial depth", customize = "Customize",
            surfaceMotion = "Grid and motion", motionSection = "Motion",
            variant = "World variant", meshVariant = "Variant", shuffle = "Shuffle", parallax = "3D parallax",
            lightAngle = "Light angle", filterAll = "All",
            parallaxCalm = "Paused while animations are off."
        static let addImage = "Add Image", uploadImages = "Add Images\u{2026}", removeImage = "Remove Image",
            dropImagesHint = "Drop images here",
            customEmptyTitle = "Bring your own studio wallpaper",
            customEmptyBody =
                "Drop photos here or click Add Image. PNG, JPEG, HEIC, TIFF, and WebP up to 50 images.",
            customLimitReached = "50 of 50 images saved. Remove one to add more.",
            customImporting = "Adding images\u{2026}",
            customPanelMessage = "Choose images to use as Chukki backgrounds.",
            customPanelPrompt = "Add",
            addImageLabel = "Add custom background image",
            addImageFullLabel = "50 of 50 custom images saved"
        static func customCount(_ n: Int, _ cap: Int = CustomWallStore.maxCount) -> String { "\(n) / \(cap)" }
        static func customRemoveLabel(_ name: String) -> String { "Remove \(name)" }
        static func customThemeLabel(_ name: String) -> String { "\(name), custom image" }
        static func customImportNotice(added: Int, skipped: Int, failed: Int) -> String? {
            if skipped > 0 && failed > 0 {
                let addedPart = added > 0 ? "Added \(added). " : ""
                return
                    "\(addedPart)\(skipped) skipped at the 50 image limit, and \(failed) couldn't be opened as images."
            }
            if skipped > 0 {
                if added == 0 { return "Reached the 50 image limit. Remove one to add more." }
                return
                    "Added \(added) \(added == 1 ? "image" : "images"). \(skipped) skipped at the 50 image limit."
            }
            if failed > 0 {
                return failed == 1
                    ? "1 file couldn't be opened as an image."
                    : "\(failed) files couldn't be opened as images."
            }
            return nil
        }
        static let workspaceLayout = "Layout and controls",
            newWindows = "Switcher and new windows", performance = "Performance and memory"
        static let finish = "Finish",
            finishNote = "Clear and Frosted turn the picture into glass behind your windows.",
            finishOwnNote = "Clear and Frosted blur this theme's own picture.",
            strength = "Strength", tint = "Tint",
            tintNote = "More makes the windows' names easier to read.",
            seeThrough = "See-through window",
            seeThroughOther = "Glass over your real desktop comes with the Desktop theme.",
            useDesktop = "Use Desktop",
            seeThroughNote =
                "Shows what lies behind Chukki, other apps too. It works the graphics chip hard while a video plays or the canvas moves."
        static let theme = "World", cell = "Cell size", gradient = "Gradient", angle = "Angle",
            grid = "Grid",
            depth = "Depth vignette", ripple = "Ripple on click", motion = "Animations",
            motionNote = "When off, views cut immediately without springs or fades.",
            motionSystem = "Controlled by Reduce Motion in macOS System Settings.",
            depthCalm = "Paused while animations are off."
        static let deskFallback =
            "Showing Graphite because Chukki couldn't read your desktop picture. Pick the theme again to retry."
        static func colour(_ i: Int) -> String { "Colour \(i)" }
        static func themeLabel(_ name: String) -> String { "\(name) theme" }
        static let snap = "Snap to grid", guides = "Alignment guides", video = "Float playing video in corner",
            videoNote = "Keeps active video visible when you pan away. Drag to any corner or pinch to resize.",
            newWith = "Profile for new windows", askEachTime = "Ask each time",
            newWithNote = "Ask each time opens the multi-browser launcher.",
            confirmCloseMultiTab = "Confirm before closing windows with multiple tabs",
            confirmCloseMultiTabNote = "Single-tab windows and standalone web apps still close right away.",
            fullScreen = "Open canvas in full screen"
        static let feedback = "Haptics and sound",
            haptics = "Trackpad haptics",
            hapticsNote = "Snaps plays on guides, sizes, and limits. All adds buttons, switches, and stacks.",
            soundFX = "Sound effects",
            soundFXNote = "Short acoustic taps and glides timed to match your actions.",
            soundVolume = "Sound volume",
            testFeedback = "Try the feedback",
            feels = ["All", "Snaps", "Off"]  // in the order of Settings.feels
        static let clickFocus = "Click inside a window to focus it",
            clickFocusNote = "Zooms a window to fit your screen whenever you click inside its page."
        static let mapOpen = "Keep minimap expanded",
            mapNote = "Stays open instead of expanding only on hover.",
            showMap = "Show minimap",
            focusBackdrop = "Focus backdrop",
            focusBackdropNote = "Dims or blurs neighboring windows behind a narrow window.",
            focusBackdrops = ["Soft blur", "Dim", "Canvas"],
            clock = "Show clock when zoomed out", toolbarPlace = "Toolbar position",
            toolbarPlaceNote = "Top Center stays clear of both the macOS Dock and vertical tab bars.",
            toolbarPlaces = ["Top Center", "Bottom Left"],
            browsers = "Installed browsers",
            browsersNote = "Enabled browsers share your canvas and appear in the + window launcher.",
            browsersKeepOne = "Keep at least one browser enabled.",
            enableAll = "Enable All",
            extBridge = "Browser extension bridge",
            extBridgeNote = "Gets tab titles, addresses and sound state faster.",
            extInstall = "Install Native Host", extReveal = "Show Extension Folder",
            extInstalled = "Native host manifest installed.",
            switcherTabs = "Search open browser tabs",
            switcherTabsNote = "Finds individual tabs across your browsers and switches directly to them.",
            switcherScope = "Default Switcher scope",
            switcherScopes = ["All", "Windows", "Tabs"],
            smartRules = "Smart rules",
            autoStackMedia = "Auto-stack music and media",
            autoStackDomain = "Auto-stack matching domains",
            autoColorProfile = "Auto-colour by profile",
            autoRescueDRM = "Move protected video to desktop",
            autoRescueDRMNote = "Brings DRM-protected video windows onto your main screen automatically.",
            applyRulesNow = "Apply Now"
        // in the order of Settings.mods
        static let keysUse = "Shortcut modifier", mods = ["Control-Option", "Control-Option-Command (for VoiceOver)"]
        static let live = "Simultaneous live windows",
            liveNote = "Windows updating at full frame rate at once. Lower counts save memory."
        // in the order of Settings.everies
        static let every = "Background refresh", everies = ["15 seconds", "30 seconds", "1 minute"]
        static func memoryBadge(_ mb: Int) -> String { mb > 0 ? "Chukki \(mb) MB" : "Memory ready" }
        static let saver = "Battery saver", saverNote = "Halves background window refresh rate while on battery.",
            startup = "Startup and window",
            login = "Open at login"
        static let loginApproval = "Allow Chukki in System Settings > General > Login Items to open at login."
        static let debug = "Debug", debugMode = "Debug Mode",
            debugNote =
                "Records dropped frames, each window's pictures, how soon a key press shows, swipes between desktops, and CPU, GPU and memory use. Stays on this Mac for 7 days, 1 GB at most. Never which key, no page titles or web addresses.",
            debugShow = "Show Logs in Finder"
        static let about = "Updates, tour, and permissions", version = "Version",
            checkPermissions = "Check Permissions",
            replayTour = "Replay Interactive Tour"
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
    enum CloseConfirm {
        static let cancel = "Cancel"
        static let dontAskAgain = "Don't ask again"
        static let unknownSubtitle = "Chukki couldn't check how many tabs are open."
        static let privateSingleNote = "Private tabs can't be reopened after closing."
        static let privateMultiNote = "Includes private windows that can't be reopened."
        static let pillWebApp = "Web app"
        static let pillUnknown = "Tabs unknown"

        static func confirmButton(_ windows: Int) -> String {
            windows == 1 ? "Close Window" : "Close \(windows) Windows"
        }
        static func singleKnown(_ tabs: Int) -> String {
            tabs == 1 ? "Close window with 1 tab?" : "Close window with \(tabs) tabs?"
        }
        static func singleAtLeast(_ tabs: Int) -> String {
            "Close window with \(tabs)+ tabs?"
        }
        static func singleUnknown(_ browser: String) -> String {
            "Close this \(browser) window?"
        }
        static func multiKnown(windows: Int, tabs: Int) -> String {
            "Close \(windows) windows with \(tabs) tabs?"
        }
        static func multiAtLeast(windows: Int, tabs: Int) -> String {
            "Close \(windows) windows with \(tabs)+ tabs?"
        }
        static func multiMixed(windows: Int) -> String {
            "Close \(windows) windows?"
        }
        static func reopenNote(_ shortcut: String) -> String {
            "You can reopen closed windows anytime with \(shortcut)."
        }
        static func multiUnknownDetail(knownTabs: Int, unknownCount: Int) -> String {
            let tabWord = knownTabs == 1 ? "tab" : "tabs"
            return "At least \(knownTabs) \(tabWord) open; \(unknownCount) couldn't be checked."
        }
        static func pillTabs(_ count: Int) -> String {
            count == 1 ? "1 tab" : "\(count) tabs"
        }
        static func pillAtLeast(_ count: Int) -> String {
            "\(count)+ tabs"
        }
        static func moreWindows(_ count: Int) -> String {
            count == 1 ? "+ 1 more window" : "+ \(count) more windows"
        }
    }
    enum Issue {
        static let title = "Report an Issue"
        static let buttonTitle = "Report Issue\u{2026}"
        static let subtitle =
            "Collects logs, displays, and system stats. Its files are deleted when this closes."
        static let notePlaceholder = "What happened or steps to reproduce (optional)"
        static let redactLabel = "Redact titles, paths, and URLs"
        static let copySummary = "Copy Summary"
        static let copied = "Copied"
        static let saveZip = "Save ZIP\u{2026}"
        static let saved = "Saved"
        static let share = "Share\u{2026}"
        static let github = "Open GitHub Issue"
        static let preparing = "Preparing diagnostic bundle\u{2026}"
        static let savePanelTitle = "Save Chukki Diagnostics"
        static let close = "Close"
        static let pillLogs = "Logs"
        static let pillSystem = "System & Displays"
        static let pillLayout = "Layout & Scenes"
        static let pillCrashes = "Crash Reports"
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
