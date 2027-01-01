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
    enum Mods { case cmd(NSEvent.ModifierFlags), hot, hotShift, none }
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
        k("splitFocus", "Open Split", "d", .hot, move),
        k("splitLast", "Split with Last Window", "d", .hotShift, windows),
        k("swapSplit", "Swap Sides", "x", .hot, move),
        k("linkedScroll", "Linked Scroll", "l", .hotShift),
        k("reloadBoth", "Reload Both", "r", .hotShift),
        k("filterLenses", "Filter Lenses", "\\", .hot),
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
        k("screenshot", "Screenshot Window", "4", .hotShift, windows),
        k("recordVideo", "Record Window Video", "5", .hotShift, windows),
        k("ocrWindow", "Copy Text from Window", "o", .hotShift, windows),
        k("moveOut", Strip.moveOut(1), "o", .hot, windows), k("bringBack", Strip.bringBack(1), "b", .hot, windows),
        // the hot key: it works also in a tile, where Command-? is Chrome's Help
        k("shortcuts", "Keyboard Shortcuts", "/", .hot, app),
        k("tour", "Interactive Tour\u{2026}"),
        k("reportIssue", "Report Issue\u{2026}"),
        // Sheet only: keys with no menu item of their own, and the gestures
        k("number", "Window 1 to 9", "1-9", .hot, jump), k("nearest", "Nearest Window", "Arrows", .hot, jump),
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

    /// Shared quick and modal shortcuts shown in both the Shortcut Sheet and Settings > Shortcuts.
    struct QuickShortcut: Identifiable {
        let id: String
        let title: String
        let cap: String
    }
    static let quickShortcutsTitle = "Quick & Modal Shortcuts"
    static func quickShortcuts(command: Bool = Settings.shared.effectiveWithCommand) -> [QuickShortcut] {
        let hk = command ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}"
        return [
            QuickShortcut(id: "quick.goto", title: "Go to Window", cap: "\u{2318}K"),
            QuickShortcut(id: "quick.splitPrivate", title: "Split / Private", cap: "\u{2325}\u{21A9}"),
            QuickShortcut(id: "quick.focusPrivate", title: "Focus / Private New", cap: "\u{21E7}\u{21A9}"),
            QuickShortcut(id: "quick.jumpBrowser", title: "Jump Browser (Launcher)", cap: "\u{2318}1-7"),
            QuickShortcut(id: "quick.confirmClose", title: "Confirm Close", cap: "\u{2318}\u{21A9}"),
            QuickShortcut(id: "quick.linkedScroll", title: "Linked Scroll (Split)", cap: "\(hk)\u{21E7}L"),
            QuickShortcut(id: "quick.reloadBoth", title: "Reload Both (Split)", cap: "\(hk)\u{21E7}R"),
            QuickShortcut(id: "quick.filterLenses", title: "Filter Lenses", cap: "\(hk)\\"),
        ]
    }

    /// The key as a cap: "⌃⌥K", "⇧⌘N", "⌥Tab". Modifiers in Apple's order. A gesture: how you do it.
    static func cap(_ k: Key, command: Bool = Settings.shared.effectiveWithCommand) -> String {
        let key = k.key == "\t" ? "Tab" : k.key == "\r" ? "\u{21A9}" : k.key.count == 1 ? k.key.uppercased() : k.key
        switch k.mods {
        case .hot: return (command ? "\u{2303}\u{2325}\u{2318}" : "\u{2303}\u{2325}") + key
        case .hotShift: return (command ? "\u{2303}\u{2325}\u{21E7}\u{2318}" : "\u{2303}\u{2325}\u{21E7}") + key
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
            return Settings.shared.effectiveWithCommand ? [.control, .option, .command] : [.control, .option]
        case .hotShift:
            return Settings.shared.effectiveWithCommand
                ? [.control, .option, .shift, .command] : [.control, .option, .shift]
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
        "scenes": "bookmark", "splitFocus": "rectangle.split.2x1.fill", "splitLast": "square.split.2x1",
        "swapSplit": "arrow.left.arrow.right", "linkedScroll": "link.circle", "reloadBoth": "arrow.clockwise",
        "filterLenses": "line.3.horizontal.decrease.circle", "applyRules": "checklist",
        "tour": "sparkles.rectangle.stack",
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
        "reportIssue": "ladybug", "screenshot": "camera", "recordVideo": "record.circle",
        "ocrWindow": "text.viewfinder",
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
            nowPlaying = "Play or pause", backToCanvas = "Back to canvas"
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
            "Layout locked. Pages still scroll and click, and four-finger tap still zooms windows. Use the arrow beside the lock to pick what stays."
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
            splitLastNeedsWindow = "Open a second window to split.",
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
                "Click a title bar, tap four fingers, or press Option-Tab to zoom in; clicks inside a window work directly."
        static let ch3Title = "Stack, split, and snap.",
            ch3Body =
                "Drag or click a window to stack and fan it out, split two windows side by side, or arrange them into a grid. The shortcuts work here too."
        static let ch4Title = "Every tab and song in reach.",
            ch4Body =
                "Find any open tab, control your music from the corner, and keep a playing video in view."
        static let ch5Title = "Tuned for your Mac."
        static var ch5Body: String {
            let mods = Settings.shared.effectiveWithCommand ? "Control-Option-Command" : "Control-Option"
            let voNote = isVoiceOverEnabledCached() ? " (VoiceOver reserves Control-Option)" : ""
            return
                "Pick a world, try trackpad and sound feedback, and start with every shortcut ready under \(mods)\(voNote)."
        }
    }
    enum Switcher {
        static let placeholder = "Windows, tabs, or > actions"
        // over 7 windows: the pick's place in the list, as there are more than show
        static func position(_ i: Int, _ n: Int) -> String { "\(i) of \(n)" }
        static func noMatch(_ q: String) -> String { "No window matches \"\(q)\"." }
    }
    enum CommandBar {
        static let actionsSection = "ACTIONS"
        static let windowsSection = "WINDOWS"
        static let tabsSection = "TABS"
        static let workbenchMenu = "Workbench"
        static let noActionMatch = "No matching action."
        static let hint = "\u{21A9} Open \u{00B7} \u{2325}\u{21A9} Split \u{00B7} > Actions"
        static let muteNeedsBridge = "Turn on the optional Google Chrome extension in Settings > Canvas to mute tabs."
        static let noTargetWindow = "Select or open a window first."
        static let noWipePair = "Open a second window to compare."
        static let watching = "Watching for changes."
        static let stoppedWatching = "Stopped watching for changes."
    }
    enum Sheet { static let title = "Keyboard Shortcuts" }
    /// The frame-rate box (Meter.swift): new pictures in the last second at each step; the lowest of the last
    /// 10 moving seconds; the longest wait for a new one; from the browser to your screen.
    enum Meter {
        static let tip =
            "Frames per second drawn by the browser, placed on the canvas, and shown on your display.\nLow is the 10-second minimum, Gap the longest wait, Delay the path to screen."
        static let chrome = "Browser", canvas = "Canvas", display = "Display", low = "Low", gap = "Gap", delay = "Delay"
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
            playNote = "Shows a compact player in the bottom-right corner when music or video plays.",
            playHelp =
                "Detects audio from browsers, Spotify, and Apple Music. Point at the bar to expand playback controls, skip tracks, or jump straight to the playing window.",
            equalizer = "Live equalizer",
            eqNote = "Reacts to live audio. Pauses when animations are off or Low Power Mode is on.",
            eqHelp =
                "Draws live audio frequencies in the expanded card and compact bar. Automatically pauses under macOS Reduce Motion or Low Power Mode to save battery.",
            eqLook = "Expanded card visualizer",
            eqLookHelp =
                "Visual style shown when you point at the Now Playing bar. Hover any card below to preview it moving.",
            eqSmall = "Compact bar visualizer",
            eqSmallHelp =
                "Visual style shown in the collapsed bottom-right bar. Hover any card below to preview it moving.",
            eqColours = "Colours",
            eqColoursNote = "Cover matches the playing track's artwork.",
            eqColoursHelp =
                "Choose a fixed gradient palette or pick Cover to pull two high-contrast colours from the current song or video artwork.",
            musicSettings = "Music Settings\u{2026}"
        static let reset = "Reset",
            rippleNone = "Turn on the Dots or Lines grid to see ripples."
        static let customize = "Customize",
            surfaceMotion = "Grid and motion", motionSection = "Motion",
            variant = "World variant", meshVariant = "Variant", shuffle = "Shuffle",
            filterAll = "All",
            worldHelp =
                "Choose a built-in studio background or drop your own images (up to 50). Controls below adjust automatically to match the selected world."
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
            newWindows = "Go to Window and new windows", performance = "Performance and memory"
        static let finish = "Finish",
            finishNote = "Clear and Frosted blur your desktop picture into glass behind windows.",
            finishOwnNote = "Clear and Frosted blur this world's image behind windows.",
            finishHelp =
                "Sharp keeps the image crisp. Clear adds a light blur, and Frosted adds a soft deep blur so window titles stay calm and readable. Available for image worlds and your own photos.",
            strength = "Strength",
            strengthNote = "Adjusts how strongly Clear or Frosted blurs the image.",
            tint = "Tint",
            tintNote = "Higher values make window titles and controls easier to read.",
            seeThrough = "See-through window",
            seeThroughOther = "Glass over your real desktop comes with the Desktop theme.",
            useDesktop = "Use Desktop",
            seeThroughNote =
                "Shows apps and your desktop behind Chukki. Uses extra graphics power while moving or playing video.",
            seeThroughHelp =
                "Only applies while Chukki is in a regular window on macOS. In full screen or with Reduce Transparency on, Chukki switches back to the cached wallpaper picture automatically."
        static let theme = "World", cell = "Cell size", gradient = "Gradient", angle = "Angle",
            grid = "Grid",
            gridHelp =
                "Draws Dots, Lines, or no grid across the canvas. Toggle anytime with \u{2318}'.",
            depth = "Depth vignette",
            depthNote = "Softly darkens screen edges as you zoom out to add depth.",
            depthHelp =
                "Fades in smoothly below 100% zoom and fades out when you focus a window.",
            ripple = "Ripple on click",
            rippleNote = "Sends a subtle wave across the grid when you click the canvas.",
            rippleHelp =
                "Appears on Dots or Lines grids when you click empty canvas space. Pauses automatically when animations or the grid are off.",
            motion = "Animations",
            motionNote = "When off, views cut immediately without springs or fades.",
            motionSystem = "Controlled by Reduce Motion in macOS System Settings.",
            depthCalm = "Paused while animations are off."
        static let deskFallback =
            "Showing Graphite because Chukki couldn't read your desktop picture. Pick the theme again to retry."
        static func colour(_ i: Int) -> String { "Colour \(i)" }
        static func themeLabel(_ name: String) -> String { "\(name) theme" }
        static let snap = "Snap to grid",
            snapHelp =
                "Aligns a window's top-left corner to the canvas grid on release. Hold Command while dragging to place freely. Shortcut: \u{21E7}\u{2318}'.",
            guides = "Alignment guides",
            guidesHelp =
                "Shows blue alignment lines and equal-gap spacing badges while dragging so windows line up cleanly. Hold Command to bypass temporarily. Shortcut: \u{2318};.",
            video = "Float playing video in corner",
            videoNote = "Shows a small corner player when you pan away from a playing video.",
            videoHelp =
                "When a browser video is playing off-screen on the canvas, Chukki floats a compact preview in the corner. Drag it to any corner, pinch to resize, or press \(Copy.cap(Copy.key("miniVideo"))) to toggle it.",
            newWith = "Chrome profile for new windows", askEachTime = "Ask each time",
            newWithNote = "Choose a default Google Chrome profile, or pick each time you open a window.",
            confirmCloseMultiTab = "Confirm before closing windows with multiple tabs",
            confirmCloseMultiTabNote = "Single-tab windows and standalone web apps still close right away.",
            confirmCloseMultiTabHelp =
                "Helps prevent closing many tabs by mistake. Private windows show an extra warning because they can't be reopened with \u{21E7}\u{2318}T.",
            fullScreen = "Open canvas in full screen",
            fullScreenNote = "Fills the display immediately on launch without a window resize transition.",
            fullScreenHelp =
                "Recommended for the smoothest trackpad gestures and full canvas space. Turn off to keep Chukki in a regular resizable window."
        static let feedback = "Haptics and sound",
            haptics = "Trackpad haptics",
            hapticsNote = "Snaps plays on guides, sizes, and limits. All adds buttons, switches, and stacks.",
            hapticsHelp =
                "macOS plays haptic taps only while a finger rests on a Force Touch trackpad. Choose Off to silence all tactile feedback.",
            soundFX = "Sound effects",
            soundFXNote = "Short acoustic taps and glides. Snaps: guides only; All: every control.",
            soundFXHelp =
                "Plays subtle synthesized cues timed to match snapping, switching, and stacking. Set volume below or choose Off to mute.",
            soundVolume = "Sound volume",
            testFeedback = "Try the feedback",
            feels = ["All", "Snaps", "Off"]  // in the order of Settings.feels
        static let clickFocus = "Click inside a window to focus it",
            clickFocusNote =
                "On: clicking a page zooms it to fill the screen. Off: interact in place; click the title bar to zoom.",
            clickFocusHelp =
                "When on, clicking anywhere inside a zoomed-out window zooms it to fill the screen.\n\nWhen off (default), clicks interact directly with links, buttons, and fields on the zoomed-out page. Click the window's title bar, press \(Copy.cap(Copy.key("focus"))), or four-finger tap to zoom in."
        static let mapOpen = "Keep minimap expanded",
            mapNote = "Always shows the full minimap instead of expanding only on hover.",
            showMap = "Show minimap",
            showMapHelp =
                "Adds a compact canvas overview in the top-right corner. Point at it to expand, or click the zoom percentage to fit all windows.",
            focusBackdrop = "Focus backdrop",
            focusBackdropNote = "How neighboring windows look behind a focused window that doesn't fill the screen.",
            focusBackdropHelp =
                "Applies when you zoom into a narrower window (such as a phone or tablet size):\n\u{2022} Soft blur: blurs other windows once and dims them calmly.\n\u{2022} Dim: darkens neighboring windows with no blur.\n\u{2022} Canvas: hides other windows behind the plain theme background.",
            focusBackdrops = ["Soft blur", "Dim", "Canvas"],
            clock = "Show clock when zoomed out",
            clockHelp =
                "Shows the current time and date on the open canvas when zoomed out, hiding automatically when you work inside a window.",
            toolbarPlace = "Toolbar position",
            toolbarPlaceNote = "Top Center clears the Dock and vertical tabs. Bottom Left uses the corner.",
            toolbarPlaceHelp =
                "Top Center (default) places the floating toolbar at the top middle so the macOS Dock and vertical tab bars stay clear. Bottom Left moves the toolbar and clock to the bottom-left corner.",
            toolbarPlaces = ["Top Center", "Bottom Left"],
            topGrabber = "Top menu indicator",
            topGrabberNote =
                "Show a subtle bar when controls hide in Focus, Split, or zoomed windows. Hover or click it to open controls.",
            topGrabberHelp =
                "Shows a slim dual-tone indicator at the top center (or top of the split seam) whenever the toolbar hides. Hover briefly or click it to reveal controls; turn off for a bare edge while keeping top-edge rest and shortcuts.",
            arrangeStyle = "Arrange wand style",
            arrangeStyleNote = "Layout applied when you click the Arrange wand in the toolbar."
        static var arrangeStyleHelp: String {
            "Sets the default layout for the Arrange wand in the toolbar. Fill Screen (\(Copy.cap(Copy.key("layout.fill")))) scales windows cleanly across your canvas. Right-click the wand anytime to pick another layout."
        }
        static let browsers = "Installed browsers",
            browsersNote = "Enabled browsers share your canvas and appear in the + window launcher.",
            browsersKeepOne = "Keep at least one browser enabled.",
            enableAll = "Enable All",
            extBridge = "Chrome extension bridge (Optional)",
            extBridgeNote =
                "Google Chrome only. Chukki works completely without it; adds faster tab search, real URLs, and tab sleeping.",
            extBridgeHelp =
                "This companion extension is completely optional. Without it, Chukki reads tabs through macOS Accessibility.\n\nInstall Native Host writes the manifest for Google Chrome (~/Library/Application Support/Google/Chrome/NativeMessagingHosts/app.chukki.bridge.json). Brave, Edge, and Dia keep working normally without it.",
            extBridgeToggle = "Enable optional Chrome bridge",
            extBridgeStep1 = "Open the bundled extension folder.",
            extBridgeStep2Pre = "Open",
            extBridgeStep2Post = "in Chrome.",
            extBridgeStep2Sub = "Turn on Developer mode, then click Load unpacked on that folder.",
            extBridgeStep3 = "Paste the 32-character Extension ID and click Install Native Host.",
            extInstall = "Install Native Host", extReveal = "Show Extension Folder",
            extInstalled = "Native host manifest installed. Reload the extension in Chrome to connect.",
            switcherTabs = "Search open browser tabs",
            switcherTabsNote =
                "Include open tabs in the All view of Go to Window. Off keeps All instant and loads tabs only in Tabs.",
            switcherTabsHelp =
                "When on, Go to Window (\(Copy.cap(Copy.key("goto")))) searches open browser tabs alongside windows in the All view.\n\nWhen off, All stays instant with zero background tab reading. Picking the Tabs filter inside Go to Window still loads open tabs on demand.",
            switcherScope = "Default Go to Window scope",
            switcherScopeNote = "Which filter opens first in Go to Window.",
            switcherScopeHelp =
                "Choose the starting view when you open Go to Window (\(Copy.cap(Copy.key("goto")))):\n\u{2022} All: windows (and tabs if enabled above).\n\u{2022} Windows: open browser windows only.\n\u{2022} Tabs: individual tabs across your browsers (loads on demand).",
            switcherScopes = ["All", "Windows", "Tabs"],
            smartRules = "Smart rules",
            smartRulesNote =
                "Group or colour matching windows automatically (for example: github.com or Pull Request).",
            smartRulesHelp =
                "Automatically stack windows or colour them by browser profile. Examples:\n\u{2022} Domain: github.com, figma.com\n\u{2022} Title: Pull Request, Weekly Sync\n\u{2022} App: Google Chrome, Safari\n\u{2022} Profile: Work, Personal\n\nClick Apply Now to run rules on your open windows.",
            autoStackMedia = "Auto-stack music and media",
            autoStackDomain = "Auto-stack matching domains",
            autoColorProfile = "Auto-colour by profile",
            autoRescueDRM = "Move protected video to desktop",
            autoRescueDRMNote =
                "Moves streaming video that blocks screen capture (like Netflix or Apple TV+) to your desktop so it plays normally.",
            autoRescueDRMHelp =
                "Some streaming services block apps from capturing their video, which otherwise shows as a black rectangle on the canvas. When on, Chukki moves those windows to your desktop automatically. Bring one back anytime from Chukki's Dock menu.",
            applyRulesNow = "Apply Now"
        // in the order of Settings.mods
        static let keysUse = "Shortcut modifier",
            keysUseNote = "Base keys held for Chukki's global shortcuts, even inside a browser page.",
            keysUseHelp =
                "Chukki uses a dedicated modifier combination so shortcuts never conflict with browser keys like \u{2318}K or \u{2318}T.\n\nPick Control-Option-Command if you use macOS VoiceOver, because VoiceOver reserves Control-Option.",
            mods = ["Control-Option", "Control-Option-Command (for VoiceOver)"]
        static let live = "Simultaneous live windows",
            liveNote = "Each live window updates at full speed and uses about 240 MB of memory.",
            liveHelp =
                "Number of windows updating live at full speed simultaneously (about 240 MB of system graphics memory each):\n\u{2022} 1: lowest memory use (~240 MB).\n\u{2022} 2 (default): smooth split-screen work (~480 MB).\n\u{2022} 4: four live windows at once (~960 MB).\n\nChanging this takes a few seconds to apply."
        // in the order of Settings.everies
        static let every = "Background refresh",
            everyNote = "How often idle windows capture a fresh thumbnail while paused.",
            everyHelp =
                "Windows outside the live slots pause live capture to save CPU and memory. Chukki refreshes their preview on this schedule, or right away when you click one.",
            everies = ["15 seconds", "30 seconds", "1 minute"]
        static func memoryBadge(_ mb: Int) -> String { mb > 0 ? "Chukki \(mb) MB" : "Memory ready" }
        static func searchNoMatch(_ q: String) -> String { "No settings match \"\(q)\"." }
        static func searchResultCount(_ n: Int) -> String { n == 1 ? "1 result" : "\(n) results" }
        static let saver = "Battery saver",
            saverModes = ["Auto", "On Battery", "Off"],
            saverNote = "Auto saves power at 20% battery or in Low Power Mode. Full speed above 20%.",
            saverHelp =
                "Controls when idle windows slow down to save battery:\n\u{2022} Auto (default): full speed while plugged in or above 20% battery; saves power at 20% or below, or when macOS Low Power Mode is on.\n\u{2022} On Battery: always slows idle windows whenever your Mac is unplugged.\n\u{2022} Off: keeps full speed at all times.\n\nThe window you're actively using always runs at full speed.",
            searchPlaceholder = "Search settings\u{2026}",
            searchLabel = "Search settings",
            searchHint = "\u{2318}F",
            searchClear = "Clear search",
            searchReturnHint = "Return to jump",
            searchEmptyHint = "Try battery, magic fit, tabs, drm, or equalizer.",
            startup = "Startup and window",
            login = "Open at login",
            loginNote = "Starts Chukki automatically when you sign in to your Mac.",
            loginHelp =
                "Managed in macOS System Settings > General > Login Items. If macOS asks for approval, allow Chukki there."
        static let loginApproval = "Allow Chukki in System Settings > General > Login Items to open at login."
        static let debug = "Debug", debugMode = "Debug Mode",
            debugNote =
                "Logs frame timing, CPU, GPU, and memory on this Mac (7 days, 1 GB max). No page titles, URLs, or keystrokes.",
            debugHelp =
                "Records local diagnostics when troubleshooting slowdowns or stutters: dropped frames, window capture pacing, key-press display latency, desktop-switch timing, and CPU, GPU, and memory use.\n\nStays on this Mac and prunes automatically after 7 days or 1 GB. Never records which key you pressed, page titles, or web addresses.",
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
            "Nothing is uploaded automatically. Temporary files are deleted when you close this sheet."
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
    enum Capture {
        static let sectionTitle = "Screenshots and recordings"
        static let saveLocation = "Save location"
        static let saveLocationNote = "Asks where to save after each capture when not set."
        static let saveLocationHelp =
            "Default folder for screenshots and recordings. Leave as Ask every time to pick a folder after each capture."
        static let askEveryTime = "Ask every time"
        static let choose = "Choose\u{2026}"
        static let chooseFolder = "Choose Folder\u{2026}"
        static let choosePrompt = "Choose"
        static let choosePanelTitle = "Choose Capture Folder"
        static let resetFolder = "Reset"
        static let copyClipboard = "Copy screenshots to clipboard"
        static let copyClipboardNote = "Paste directly into chat or docs after taking a screenshot."
        static let copyClipboardHelp =
            "Copies the captured PNG to the clipboard immediately alongside saving. Video recordings offer a Copy File button on their card."
        static let quality = "Recording quality"
        static let qualityNote = "Hardware H.264 (.mp4) for universal playback."
        static let qualityHelp =
            "30 fps keeps files small; 60 fps captures smooth scrolling and video using Apple Silicon hardware encoding."
        static let fpsOptions = ["30 fps", "60 fps"]
        static let includePointer = "Include pointer in screenshots"
        static let includePointerNote = "Off keeps screenshots clean by default."
        static let includePointerHelp =
            "Draws the pointer onto screenshots taken inside a window. Turn off to keep screenshots cursor-free."
        static let savePopoverTitle = "Where should captures save?"
        static let savePopoverNote = "Captured intact. Pick once for future captures."
        static let rememberFolder = "Save here automatically next time"
        static let waitingFolder = "Waiting for folder choice"
        static let saved = "Saved"
        static let savedAndCopied = "Saved and copied"
        static let copied = "Copied to clipboard"
        static let copy = "Copy"
        static let copyFile = "Copy File"
        static let copyOnly = "Copy Only"
        static let reveal = "Reveal"
        static let discard = "Discard"
        static let done = "Done"
        static let pause = "Pause"
        static let resume = "Resume"
        static let stop = "Stop"
        static let stopRecording = "Stop Recording"
        static let screenshotWindow = "Screenshot window"
        static let recordWindow = "Record window video"
        static let stopRecordingTip = "Stop recording"
        static let stopRecordingLabel = "Stop window recording"
        static let recordingBarLabel = "Window recording controls"
        static func stripRecordingTip(_ time: String) -> String {
            "Recording \(time) \u{00B7} Click to stop"
        }
        static func stripRecordingPausedTip(_ time: String) -> String {
            "Recording paused \(time) \u{00B7} Click to stop"
        }
        static let dragHint = "Drag to share into another app or Finder"
        static let noWindow = "Select or hover a window first."
        static let hiddenBlocked = "Show this window before capturing it."
        static let captureFailed = "Could not capture this window right now."
        static let writeFailed = "Could not save capture to that folder."
        static let emptyRecording = "No frames were recorded."
        static let recordingFailed = "Recording could not be finalized."
        static let lowDiskSpace = "Not enough free disk space to start recording."
        static let lowDiskStopped = "Recording stopped early because disk space is low."
        static let voiceScreenshotReady = "Screenshot captured. Choose a save folder."
        static let voiceScreenshotSaved = "Screenshot saved."
        static let voiceRecordingStarted = "Recording started."
        static let voiceRecordingReady = "Recording finished. Choose a save folder."
        static let voiceRecordingSaved = "Recording saved."
        static func savedFolderDefault(_ name: String) -> String { "Saved to \(name) (default)" }
        static func savedFolderOnce(_ name: String) -> String { "Saved to \(name)" }
    }
    enum Companion {
        static let sectionTitle = "Canvas Apps"
        static let sectionNote =
            "Only apps you turn on here join the canvas and can split beside browsers."
        static let sectionHelp =
            "Only standard windows (300x200 or larger) join the canvas. Spotlight, Paste, launchers, sheets, dialogs, and other apps stay on your desktop."
        static let emptyState = "No canvas apps enabled yet. Turn on an app below or click Add App."
        static let emptyStateNoCatalog = "No canvas apps enabled yet. Click Add App to pick one."
        static let addApp = "Add App\u{2026}"
        static let addPanelTitle = "Add Canvas App"
        static let addPanelPrompt = "Add"
        static let sendBack = "Send Back to Desktop"
        static let pullHere = "Pull Window Here"
        static let noPullable = "No eligible desktop windows to pull."
        static let notInstalled = "Not installed"
        static let running = "Running"
        static let onCanvas = "On canvas"
        static let refusedBrowser = "Browsers are managed in Canvas > Installed browsers."
        static let refusedSystem = "Launchers and system panels can't join the canvas."
        static let refusedBundle = "Chukki can't add that app."
    }
    enum Context {
        static func sent(to app: String) -> String { "Sent to \(app)" }
        static func ocrCopied(_ lines: Int) -> String { lines == 1 ? "Copied 1 line." : "Copied \(lines) lines." }
        static let ocrEmpty = "No text found."
        static let ocrNoWindow = "Select or hover a window first."
        static let ocrHiddenBlocked = "Show this window before copying text."
        static let ocrFailed = "Couldn't read text from this window."
        static let ocrNoAccess = "Accessibility permission is needed to paste automatically."
        static let copyText = "Copy Text"
        static let dragContextTip = "Drop on a window to send"
        static let dropNoLink = "No link found to send from this window."
        static func ocrVoiceCopied(_ lines: Int) -> String {
            lines == 1 ? "Copied 1 line of text to clipboard." : "Copied \(lines) lines of text to clipboard."
        }
        static let ocrVoiceEmpty = "No text found in this window."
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
