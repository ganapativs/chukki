// Links: the address of a window's page, to copy or to share with the Mac's own share menu, and Chrome's Reopen.
import AppKit

/// The address as a link: Chrome's field leaves https:// out. nil: an empty tab, or words you are typing.
func pageLink(_ s: String?) -> URL? {
    guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
        !s.contains(" "), s.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    if let u = URL(string: s), let k = u.scheme,
        s.hasPrefix(k + "://") || ["about", "data", "mailto", "javascript", "vbscript"].contains(k.lowercased())
    {
        return ["http", "https", "file", "chrome", "chrome-extension"].contains(k.lowercased()) ? u : nil
    }
    guard let host = s.split(separator: "/").first, host.contains(".") || host.hasPrefix("localhost") else {
        return nil
    }
    return URL(string: (host.hasPrefix("localhost") || host.hasPrefix("127.") ? "http://" : "https://") + s)
}

// a test never writes over what you copied
let linkBoard = hooks ? NSPasteboard(name: .init("app.chukki.test")) : .general

extension CanvasView {
    /// The windows' links, in their order. Chrome answers off the main thread. ponytail: a page that fills the
    /// screen has no address field and gives none.
    private func links(_ ts: [Tile], _ then: @escaping ([URL]) -> Void) {
        let asked = ts.compactMap { t in t.pid.map { (t.id, $0, t.ax) } }
        axQueue.async { [weak self] in
            let us = asked.compactMap { id, pid, ax in
                axWindow(id, pid: pid, known: ax).flatMap { w in
                    pageLink(axString(w, kAXDocumentAttribute))
                        ?? pageLink(addressField(w).flatMap { axString($0, kAXValueAttribute) })
                }
            }
            DispatchQueue.main.async {
                guard let self, !Tile.quitting else { return }
                log("links: \(us.count) of \(asked.count) windows")  // never the address itself
                if us.isEmpty { self.showToast(Copy.Toast.noLink) } else { then(us) }
            }
        }
    }
    func copyLinks(_ ts: [Tile]) {
        links(ts) { [weak self] us in
            linkBoard.clearContents()
            linkBoard.setString(us.map(\.absoluteString).joined(separator: "\n"), forType: .string)
            haptic(.press)
            self?.showToast(Copy.Toast.copied(us.count))
        }
    }
    /// The Mac's share menu, at `v` (a button) or at the window's name.
    func share(_ ts: [Tile], from v: NSView? = nil) {
        links(ts) { [weak self] us in
            guard let self else { return }
            let r = ts.first.map { self.cam.toView($0.layer.frame) } ?? .zero
            let name = CGRect(x: r.minX, y: r.maxY, width: min(r.width, 160), height: CanvasView.header).intersection(
                self.bounds)
            let here: NSView
            let at: CGRect
            if let v, v.window != nil {
                here = v
                at = v.bounds
            } else {
                here = self
                at = name.isEmpty ? CGRect(x: self.bounds.midX, y: self.bounds.midY, width: 1, height: 1) : name
            }
            NSSharingServicePicker(items: us).show(
                relativeTo: at, of: here, preferredEdge: here === self ? .minY : .maxY)
            log("share: the menu shows")
        }
    }
    @objc func copyLinkItem(_ i: NSMenuItem) { copyLinks(meant(i)) }
    @objc func shareItem(_ i: NSMenuItem) { if let t = tiles[CGWindowID(i.tag)] { share(targets(t)) } }
    /// File > Reopen Last Closed: Chrome's own, so a window comes back with its tabs. ponytail: Chrome asks the
    /// profile it used last.
    @objc func reopenClosed() {
        let bid =
            NewWindowPopoverView.resolvedBrowserID(
                browsers: BrowserRegistry.shared.installedBrowsers(),
                focusBrowserID: focus?.app?.bundleIdentifier) ?? chromeID
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.processIdentifier
        else { return }
        axQueue.async { [weak self] in
            let ok = chromeFile(pid, .reopenClosed, bundleID: bid)
            let m = ok ? [] : chromeMenu(pid, "File")
            let i = FileItem.reopenClosed.rawValue
            // greyed in Chrome's own menu; a menu that cannot be read says nothing
            let none = bid == chromeID && m.count > i && !axBool(m[i], kAXEnabledAttribute)
            log("reopen: \(ok ? "asked" : none ? "browser has nothing to reopen" : "browser did not take it")")
            if none { DispatchQueue.main.async { self?.showToast(Copy.Toast.nothingClosed) } }
        }
        pollFast = max(pollFast, CACurrentMediaTime() + 3)
    }
}
