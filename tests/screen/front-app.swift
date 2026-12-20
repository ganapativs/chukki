// front-app.swift: an app with no window and no tile that takes the front and keeps it until it is ended, as a
// music app does when its song is played. Ends by itself after 20 s.
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
DispatchQueue.main.async { app.activate(ignoringOtherApps: true) }
DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(0) }
app.run()
