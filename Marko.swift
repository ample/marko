import Cocoa
import WebKit

/* One decision type shared by the close prompt and the quit prompt. Keeping it
   pure makes the unsaved-changes guard verifiable without a modal alert. */
enum CloseChoice { case save, discard, cancel }

private func jsLiteral(_ s: String) -> String {
    let d = (try? JSONEncoder().encode(s)) ?? Data()
    return String(data: d, encoding: .utf8) ?? "\"\""
}

// Scratch folder for --selftest output (never touches the user's documents).
private func selfTestDir() -> String {
    let d = NSTemporaryDirectory() + "marko-selftest"
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

private func modDate(_ u: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
}

// Diagnostics are off unless explicitly requested (MARKO_DEBUG=1 or --selftest):
// some entries include snippets of document text, so end users shouldn't get a
// log file in /tmp by default.
private func debugLog(_ line: String) {
    guard ProcessInfo.processInfo.environment["MARKO_DEBUG"] != nil
            || CommandLine.arguments.contains("--selftest") else { return }
    let path = "/tmp/marko-debug.log"
    let prior = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    try? (prior + "\(Date()): " + line + "\n").write(toFile: path, atomically: true, encoding: .utf8)
}

// With .fullSizeContentView the webview covers the hidden titlebar and eats
// mouse-downs, leaving nothing to grab. This clear strip lives in the empty
// band above the document and turns a drag there into a window drag.
final class DragStrip: NSView {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.zoom(nil); return }
        window?.performDrag(with: event)
    }
    override var acceptsFirstResponder: Bool { false }
}

final class Bridge: NSObject, WKScriptMessageHandler {
    weak var doc: MarkoWindow?
    init(doc: MarkoWindow) { self.doc = doc }

    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let t = d["type"] as? String else { return }
        let markdown = d["markdown"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let doc = self?.doc else { return }
            switch t {
            case "new":     doc.owner?.newDocument()
            case "open":    doc.owner?.openDocument()          // fills blank or opens new window
            case "save":    doc.writeActive(markdown: markdown)
            case "saveAs":  doc.saveAs(markdown: markdown)
            case "reload":  doc.reload()
            case "changed": doc.window.isDocumentEdited = true
            case "theme":
                if let v = d["value"] as? String { doc.setChrome(v) }
            case "toggleTheme": doc.owner?.toggleTheme()
            case "settings":   doc.owner?.showSettings()
            case "zoom":
                if let z = d["level"] as? Double {
                    UserDefaults.standard.set(z, forKey: "MarkoZoomLevel")
                }
            case "log":     debugLog(String(describing: d["text"] ?? ""))
            case "layoutGet":
                // Table column widths are presentation-only metadata. Reply with
                // the saved JSON for this path (or an empty array) via the bridge.
                if let p = d["path"] as? String {
                    let all = UserDefaults.standard.dictionary(forKey: "MarkoTableLayouts") ?? [:]
                    var json = "[]"
                    if let v = all[p],
                       let data = try? JSONSerialization.data(withJSONObject: v),
                       let str = String(data: data, encoding: .utf8) { json = str }
                    var lit = "\"\""
                    if let pd = try? JSONSerialization.data(withJSONObject: [p]),
                       let ps = String(data: pd, encoding: .utf8) {
                        lit = String(ps.dropFirst().dropLast())
                    }
                    doc.eval("window.Native.applyLayout(\(lit), \(json)); true")
                }
            case "layoutSet":
                if let p = d["path"] as? String, let widths = d["widths"] {
                    var all = UserDefaults.standard.dictionary(forKey: "MarkoTableLayouts") ?? [:]
                    all[p] = widths
                    UserDefaults.standard.set(all, forKey: "MarkoTableLayouts")
                }
            case "copy":
                // Toolbar "Copy Markdown" / "Copy file path". loadHTMLString gives
                // an opaque origin, so WebKit's navigator.clipboard is unavailable;
                // AppKit writes plain text to the system pasteboard instead.
                if let text = d["text"] as? String {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    debugLog("COPY bytes=\(text.utf8.count) head=" +
                             String(text.prefix(40)).replacingOccurrences(of: "\n", with: "\\n"))
                }
            case "openLink":
                // Only the link editor's explicit "Open" opens a URL. A plain
                // click on a rendered link is blocked by the nav delegate.
                if let raw = d["url"] as? String, let u = URL(string: raw),
                   let scheme = u.scheme?.lowercased(),
                   ["http", "https", "mailto", "tel"].contains(scheme) {
                    NSWorkspace.shared.open(u)
                    debugLog("OPENLINK \(raw)")
                }
            default: break
            }
        }
    }
}

// One controller per window: its own webview, file, dirty flag and edit history.
final class MarkoWindow: NSObject, WKNavigationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var bridge: Bridge!
    weak var owner: AppDelegate?
    var onClose: (() -> Void)?
    var currentURL: URL?
    var openedModificationDate: Date?
    var initialFile: URL?
    var webReady = false
    var wantsSelfTest = false
    var stagger = 0
    var injectedCloseChoice: CloseChoice?   // --selftest only; nil = real alert

    init(owner: AppDelegate, initialFile: URL?, selfTest: Bool = false, stagger: Int = 0) {
        super.init()
        self.owner = owner
        self.initialFile = initialFile
        self.wantsSelfTest = selfTest
        self.stagger = stagger
        buildWindow()
        loadHTML()
    }

    // MARK: - window

    func buildWindow() {
        let r = NSRect(x: 0, y: 0, width: 1000, height: 720)
        window = NSWindow(contentRect: r,
            // No .fullSizeContentView: keep the (transparent, title-hidden) titlebar as a
            // real frame region the window server drags natively.
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = initialFile?.lastPathComponent ?? "Untitled"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = true
        setChrome(NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light")
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.center()
        let d = CGFloat(stagger * 28)
        window.setFrameOrigin(NSPoint(x: window.frame.origin.x + d, y: window.frame.origin.y - d))
        window.makeKeyAndOrderFront(nil)

        let cfg = WKWebViewConfiguration()
        bridge = Bridge(doc: self)
        cfg.userContentController.add(bridge, name: "native")
        web = WKWebView(frame: window.contentView!.bounds, configuration: cfg)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        window.contentView?.addSubview(web)

        // Clear drag band: x=80 clears the traffic lights, the right-hand gap
        // clears the floating pill toolbar. Document content starts at 78px.
        let cv = window.contentView!
        let w = max(120, cv.bounds.width - 330)
        let strip = DragStrip(frame: NSRect(x: 80, y: cv.bounds.height - 34, width: w, height: 34))
        strip.autoresizingMask = [.width, .minYMargin]
        cv.addSubview(strip, positioned: .above, relativeTo: web)
        // One-time structural proof that the drag band is the topmost hit target
        // and that a real (non-fullSize) titlebar region exists above the content.
        let probe = cv.hitTest(NSPoint(x: 200, y: cv.bounds.height - 16))
        let probeName = probe.map { NSStringFromClass(type(of: $0)) } ?? "none"
        debugLog("WINDOW created title=\(window.title) drag=\(NSStringFromRect(strip.frame)) movable=\(window.isMovableByWindowBackground) frameH=\(window.frame.height) contentH=\(cv.bounds.height) dragHit=\(probeName)")
    }

    func loadHTML() {
        var html = ""
        if let u = Bundle.main.url(forResource: "index", withExtension: "html"),
           let s = try? String(contentsOf: u, encoding: .utf8) { html = s }
        else {
            html = "<h1>index.html missing</h1>"
        }
        html = html.replacingOccurrences(of: "__TOKEN__", with: "")
        web.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ w: WKWebView, decidePolicyFor n: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // A click on a rendered link must not replace the editor with a website.
        // Opening a link is an explicit action from the link editor instead.
        if n.navigationType == .linkActivated {
            debugLog("LINK CLICK blocked: \(n.request.url?.absoluteString ?? "nil")")
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        let isNew = initialFile == nil
        applyAppearance()
        webReady = true
        let z = UserDefaults.standard.object(forKey: "MarkoZoomLevel") as? Double ?? 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.eval("window.Native.setZoom(\(z)); true")
        }
        if let u = initialFile {
            initialFile = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.open(u) }
        } else if isNew {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.eval("window.Native.focus(); true")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self else { return }
            self.eval("""
            window.webkit.messageHandlers.native.postMessage({type:'log', text:
              'NATIVE=' + NATIVE +
              ' | title=' + document.title +
              ' | pill=' + (!!document.querySelector('#pill')) +
              ' | docHead=' + JSON.stringify(document.querySelector('#doc').innerText.slice(0,180)) +
              ' | theme=' + document.documentElement.dataset.theme +
              ' | zoom=' + getComputedStyle(document.documentElement).getPropertyValue('--z').trim() +
              ' | sheetW=' + Math.round(document.querySelector('#sheet').getBoundingClientRect().width) +
              ' | winW=' + document.documentElement.clientWidth +
              ' | cur=' + cur + ' | timer=' + (saveTimer !== null) +
              ' | focused=' + (document.activeElement === document.querySelector('#doc'))}); true
            """)
        }
        if wantsSelfTest { scheduleSelfTest() }
    }

    func scheduleSelfTest() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self = self else { return }
            if self.currentURL == nil {
                // New/untitled document: exercise the save chain without a GUI
                // panel. WKWebView rejects synthetic DOM edits when the session
                // is locked, so the JS editing+serialization path is covered by
                // the browser smoke test instead.
                debugLog("SELFTEST new-document path (no panel)")
                self.writeActive(markdown: "SELFTEST NEWFILE\n")
            } else {
                self.eval("""
                (function(){
                  const h = document.querySelector('h1') || document.querySelector('p');
                  const r = document.createRange(); r.selectNodeContents(h); r.collapse(false);
                  const s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
                  document.execCommand('insertText', false, ' SELFTEST');
                  window.webkit.messageHandlers.native.postMessage({type:'log',
                    text:'SELFTEST edited head=' + JSON.stringify(window.__getMarkdown().slice(0,90))});
                  window.__nativeSave();
                })(); true
                """)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard let self = self else { return }
            self.eval("""
            (function(){
              window.webkit.messageHandlers.native.postMessage({type:'log',
                text:'AFTER SAVE title=' + document.title + ' dirty=' + window.Native.isDirty()});
              // Exercise the Markdown list input rule inside the real WKWebView.
              const p = document.createElement('p');
              p.appendChild(document.createTextNode('*'));
              doc.appendChild(p);
              const r = document.createRange(); r.setStart(p.firstChild, 1); r.collapse(true);
              const s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
              const ok = tryAutoList();
              clearTimeout(saveTimer);
              window.webkit.messageHandlers.native.postMessage({type:'log',
                text:'LIST RULE ok=' + ok +
                     ' dom=' + JSON.stringify(doc.innerHTML.slice(-70)) +
                     ' md=' + JSON.stringify(docToMarkdown().slice(-40))});
            })(); true
            """)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
            guard let self = self else { return }
            let p2 = selfTestDir() + "/sample.md"
            try? "# Second document\n\nSelf-test sample.\n".write(toFile: p2, atomically: true, encoding: .utf8)
            self.open(URL(fileURLWithPath: p2))
            self.eval("window.webkit.messageHandlers.native.postMessage({type:'log', text:'SELFTEST second title=' + document.title}); true")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { [weak self] in
            self?.owner?.runFeatureSelfTest()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.owner?.runCopySelfTest()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.2) { [weak self] in
            self?.owner?.runLinkSelfTest()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.4) { [weak self] in
            self?.owner?.runEditingSelfTest()
        }
    }

    func eval(_ js: String) {
        web.evaluateJavaScript(js) { _, err in
            if let e = err { debugLog("JSERROR: \(e.localizedDescription)") }
        }
    }

    // MARK: - window chrome / theme

    func setChrome(_ theme: String) {
        let dark = theme == "dark"
        // Matches --bg in index.html: #ffffff light / #1c1c1e dark.
        window.backgroundColor = dark
            ? NSColor(srgbRed: 0.1098, green: 0.1098, blue: 0.1176, alpha: 1)
            : NSColor.white
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        debugLog("CHROME theme=\(theme) dark=\(dark)")
    }

    // A fresh, untouched empty canvas can be filled in place by Open…
    var canReuseBlank: Bool { currentURL == nil && !window.isDocumentEdited && webReady }

    // MARK: - file I/O

    func open(_ u: URL) {
        guard let text = try? String(contentsOf: u, encoding: .utf8) else {
            alert("Could not read \(u.lastPathComponent)"); return
        }
        currentURL = u
        openedModificationDate = modDate(u)
        window.title = u.lastPathComponent
        window.representedURL = u
        window.isDocumentEdited = false
        owner?.noteRecent(u)
        eval("Native.load(\(jsLiteral(u.path)), \(jsLiteral(text)))")
    }

    func saveDocument()   { eval("window.__nativeSave()") }
    func saveAsDocument() { eval("window.__nativeSaveAs()") }
    func closeDocument()  { window.performClose(nil) }

    func writeActive(markdown: String) {
        guard let u = currentURL else {
            debugLog("SAVEAS bytes=\(markdown.utf8.count) head=\(markdown.prefix(50))")
            if owner?.selftest == true {
                // Deterministic new-file path for --selftest (no GUI panel needed).
                write(markdown, to: URL(fileURLWithPath: selfTestDir() + "/newfile.md"))
            } else {
                saveAs(markdown: markdown)
            }
            return
        }
        write(markdown, to: u)
    }

    func write(_ text: String, to u: URL) {
        if let opened = openedModificationDate, let onDisk = modDate(u),
           onDisk.timeIntervalSince(opened) > 0.000001 {
            let a = NSAlert()
            a.messageText = "This file changed on disk"
            a.informativeText = "Overwrite the version on disk with your edits?"
            a.addButton(withTitle: "Overwrite")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return }
        }
        keepRevision(u)
        do {
            try text.write(to: u, atomically: true, encoding: .utf8)
            currentURL = u
            window.title = u.lastPathComponent
            window.representedURL = u
            window.isDocumentEdited = false
            openedModificationDate = modDate(u)
            owner?.noteRecent(u)
            eval("Native.markSaved(\(jsLiteral(u.path)), \(jsLiteral(text)))")
            debugLog("SWIFT WRITE OK: \(u.lastPathComponent) bytes=\(text.utf8.count)")
        } catch { alert("Save failed: \(error.localizedDescription)") }
    }

    func saveAs(markdown: String, completion: ((Bool) -> Void)? = nil) {
        let p = NSSavePanel()
        p.allowedFileTypes = ["md"]
        p.nameFieldStringValue = currentURL?.lastPathComponent ?? "Untitled.md"
        p.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let u = p.url else { completion?(false); return }
            self?.write(markdown, to: u)
            completion?(self?.window.isDocumentEdited == false)
        }
    }

    func reload() {
        guard let u = currentURL else { return }
        open(u)
    }

    private func keepRevision(_ u: URL) {
        let base = NSHomeDirectory() + "/Library/Application Support/Marko/history"
        let slot = base + "/" + String(abs(u.path.hashValue))
        try? FileManager.default.createDirectory(atPath: slot, withIntermediateDirectories: true)
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"; fmt.timeZone = TimeZone(secondsFromGMT: 0)
        if let data = try? Data(contentsOf: u) {
            try? data.write(to: URL(fileURLWithPath: slot + "/" + fmt.string(from: Date()) + ".md"))
        }
    }

    private func alert(_ s: String) {
        let a = NSAlert(); a.messageText = s; a.runModal()
    }

    // MARK: - format / theme

    func formatBold()   { eval("(function(){doc.focus();fmt('bold');markChanged();})()") }
    func formatItalic() { eval("(function(){doc.focus();fmt('italic');markChanged();})()") }
    // Settings owns the appearance preference; the view-menu toggle routes
    // through AppDelegate so every window and the Settings panel stay in sync.
    func applyAppearance() {
        let fallback = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        applyTheme(owner?.resolvedTheme() ?? fallback)
    }

    func applyTheme(_ theme: String) {
        setChrome(theme)                         // titlebar band + window appearance
        eval("Native.setTheme(\(jsLiteral(theme))); true")
    }

    // MARK: - close / dirty

    static func closeChoice(for r: NSApplication.ModalResponse) -> CloseChoice {
        switch r {
        case .alertFirstButtonReturn:  return .save
        case .alertSecondButtonReturn: return .discard
        default:                       return .cancel
        }
    }

    func windowShouldClose(_ s: NSWindow) -> Bool {
        guard s.isDocumentEdited else { return true }
        let choice: CloseChoice
        if let injected = injectedCloseChoice {
            choice = injected
        } else {
            let a = NSAlert()
            a.messageText = "Save changes before closing?"
            a.informativeText = "Your changes have not been saved yet."
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Discard")
            a.addButton(withTitle: "Cancel")
            choice = MarkoWindow.closeChoice(for: a.runModal())
        }
        switch choice {
        case .save:
            /* evaluateJavaScript is asynchronous: returning true here would let
               macOS tear the window down BEFORE the bytes reach the disk. Defer
               the close and re-run performClose only once the save has landed. */
            saveMarkdownThenClose(s)
            return false
        case .discard:
            s.isDocumentEdited = false
            return true
        case .cancel:
            return false
        }
    }

    func markdownForSave(_ completion: @escaping (String) -> Void) {
        web.evaluateJavaScript("window.Native.getMarkdown()") { value, err in
            if let e = err { debugLog("JSERROR: \(e.localizedDescription)") }
            completion(value as? String ?? "")
        }
    }

    func saveMarkdownThenClose(_ s: NSWindow) {
        markdownForSave { [weak self] md in
            guard let self = self else { return }
            debugLog("CLOSE SAVE bytes=\(md.utf8.count)")
            if self.currentURL != nil {
                self.writeActive(markdown: md)
                if !s.isDocumentEdited { s.performClose(nil) }
            } else {
                self.saveAs(markdown: md) { ok in
                    if ok && !s.isDocumentEdited { s.performClose(nil) }
                }
            }
        }
    }

    func windowWillClose(_ n: Notification) { onClose?() }
}

// MARK: - application coordinator

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var docs: [MarkoWindow] = []
    var pendingOpenPaths: [String] = []
    var selftest = false
    var forceDark = false
    var injectedQuitChoice: CloseChoice?    // --selftest only; nil = real alert
    private var recentSubmenu: NSMenu!
    private var settingsWindow: NSWindow?
    private var settingsSegment: NSSegmentedControl?

    // Self-tests use isolated keys so they never touch the user's preferences.
    private var themeModeKey: String { selftest ? "MarkoThemeModeSelftest" : "MarkoThemeMode" }
    private var recentsKey: String { selftest ? "MarkoRecentFilesSelftest" : "MarkoRecentFiles" }
    private let recentsLimit = 10

    var themeMode: String { UserDefaults.standard.string(forKey: themeModeKey) ?? "system" }

    func resolvedTheme() -> String {
        if forceDark { return "dark" }
        switch themeMode {
        case "light": return "light"
        case "dark":  return "dark"
        default:
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
        }
    }

    private func setAppAppearance() {
        switch themeMode {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":  NSApp.appearance = NSAppearance(named: .darkAqua)
        default:      NSApp.appearance = nil
        }
    }

    func setThemeMode(_ mode: String) {
        UserDefaults.standard.set(mode, forKey: themeModeKey)
        applyThemeMode()
        debugLog("THEME set mode=\(mode) resolved=\(resolvedTheme())")
    }

    func applyThemeMode() {
        setAppAppearance()
        let t = resolvedTheme()
        docs.forEach { $0.applyTheme(t) }
        syncSettingsUI()
        debugLog("THEME apply mode=\(themeMode) resolved=\(t) windows=\(docs.count)")
    }

    private func syncSettingsUI() {
        settingsSegment?.selectedSegment = ["system", "light", "dark"].firstIndex(of: themeMode) ?? 0
    }

    var active: MarkoWindow? {
        let key = NSApp.keyWindow
        return docs.first { $0.window === key } ?? docs.last
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        selftest = CommandLine.arguments.contains("--selftest")
        // Deterministic theme for screenshots / verification wins over a saved pref.
        forceDark = CommandLine.arguments.contains("--dark")
        if forceDark { NSApp.appearance = NSAppearance(named: .darkAqua) }
        else { setAppAppearance() }
        buildMenu()
        observeAppearance()

        let argPaths = CommandLine.arguments.dropFirst().filter { $0.hasPrefix("/") }
        var paths = pendingOpenPaths + argPaths
        pendingOpenPaths = []
        var seen = Set<String>()
        paths = paths.filter { seen.insert($0).inserted }

        if paths.isEmpty {
            newWindow(with: nil, selfTest: selftest)
        } else {
            for (i, p) in paths.enumerated() {
                newWindow(with: URL(fileURLWithPath: p), selfTest: i == 0 && selftest)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        dumpMenus()
    }

    func newWindow(with url: URL?, selfTest: Bool = false) {
        let d = MarkoWindow(owner: self, initialFile: url, selfTest: selfTest, stagger: docs.count)
        d.onClose = { [weak self, weak d] in
            guard let self = self, let d = d else { return }
            self.docs.removeAll { $0 === d }
        }
        docs.append(d)
    }

    private func dumpMenus() {
        var s = ""
        NSApp.mainMenu?.items.forEach { mi in
            s += "[\(mi.title)] "
            mi.submenu?.items.forEach { sub in s += "{\(sub.title)=\(sub.keyEquivalent)} " }
            s += "\n"
        }
        menuNeedsUpdate(recentSubmenu)
        let editMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu
        let paste = editMenu?.item(withTitle: "Paste")
        debugLog("ARGS: \(CommandLine.arguments)\nMENUS:\n" + s +
                 "RECENT_SUBMENU: " + recentSubmenu.items.map { $0.title }.joined(separator: " | ") +
                 " | PASTE_ACTION=" + String(describing: paste?.action) +
                 " PASTE_KEY=" + (paste?.keyEquivalent ?? "nil") +
                 " | THEME_MODE=" + themeMode + " RESOLVED=" + resolvedTheme())
    }

    // MARK: - feature self-test (scratch data only)

    func runFeatureSelfTest() {
        /* Unsaved-changes guard: exercise the decision logic WITHOUT showing a
           modal alert. This covers Cmd+Q, which never calls windowShouldClose. */
        let w = active
        w?.window.isDocumentEdited = true
        let dirtyCount = dirtyWindows().count
        injectedQuitChoice = .cancel
        let quitCancel = applicationShouldTerminate(NSApp) == .terminateCancel
        injectedQuitChoice = nil
        w?.injectedCloseChoice = .cancel
        let closeCancel = w?.windowShouldClose(w!.window) == false
        w?.injectedCloseChoice = .discard
        let closeDiscard = w?.windowShouldClose(w!.window) == true
        w?.injectedCloseChoice = nil
        debugLog("SELFTEST QUITGUARD dirty=\(dirtyCount)" +
                 " quitCancel=\(quitCancel)" +
                 " closeCancelKeepsOpen=\(closeCancel)" +
                 " closeDiscardCloses=\(closeDiscard)" +
                 " saveChoice=\(MarkoWindow.closeChoice(for: .alertFirstButtonReturn) == .save)" +
                 " discardChoice=\(MarkoWindow.closeChoice(for: .alertSecondButtonReturn) == .discard)")
        let dir = selfTestDir()
        for name in ["recent-a.md", "recent-b.md"] {
            try? "# \(name)".write(toFile: dir + "/" + name, atomically: true, encoding: .utf8)
        }
        noteRecent(URL(fileURLWithPath: dir + "/recent-a.md"))
        noteRecent(URL(fileURLWithPath: dir + "/recent-b.md"))
        menuNeedsUpdate(recentSubmenu)
        debugLog("SELFTEST RECENTS=" + recentSubmenu.items.map { $0.title }.joined(separator: "|") +
                 " PATHS=" + recentPaths().joined(separator: "|"))
        debugLog("SELFTEST THEME mode=" + themeMode + " resolved=" + resolvedTheme() +
                 " pasteboard=" + (NSPasteboard.general.string(forType: .string) ?? "nil"))

        showSettings()
        debugLog("SELFTEST SETTINGS window=" + (settingsWindow?.title ?? "nil") +
                 " segments=" + String(settingsSegment?.segmentCount ?? -1) +
                 " selected=" + String(settingsSegment?.selectedSegment ?? -1))
        setThemeMode("dark")
        debugLog("SELFTEST THEME DARK mode=" + themeMode + " resolved=" + resolvedTheme() +
                 " appearance=" + (NSApp.appearance?.name.rawValue ?? "nil") +
                 " selected=" + String(settingsSegment?.selectedSegment ?? -1))
        setThemeMode("system")

        // Exercise the HR input rule and the smart-paste bridge in the real
        // WKWebView. Scratch document only; autosave is cancelled.
        active?.eval("""
        (function(){
          const p = document.createElement('p'); p.appendChild(document.createTextNode('--'));
          doc.innerHTML = ''; doc.appendChild(p);
          const r = document.createRange(); r.setStart(p.firstChild, 2); r.collapse(true);
          const s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
          const ok = tryAutoRule('-');
          clearTimeout(saveTimer);
          window.webkit.messageHandlers.native.postMessage({type:'log',
            text:'SELFTEST RULE ok=' + ok +
                 ' dom=' + JSON.stringify(doc.innerHTML) +
                 ' md=' + JSON.stringify(docToMarkdown())});

          doc.innerHTML = '<p>Paste this link</p>';
          const t = doc.firstChild.firstChild;
          const r2 = document.createRange(); r2.setStart(t, 0); r2.setEnd(t, t.nodeValue.length);
          const s2 = window.getSelection(); s2.removeAllRanges(); s2.addRange(r2);
          const kind = window.Native.pasteText('https://example.com/spec');
          clearTimeout(saveTimer);
          window.webkit.messageHandlers.native.postMessage({type:'log',
            text:'SELFTEST PASTE kind=' + kind +
                 ' dom=' + JSON.stringify(doc.innerHTML) +
                 ' md=' + JSON.stringify(docToMarkdown())});
        })(); true
        """)
        // Leave no trace in the user's real preferences.
        removeSelfTestPrefs()
    }

    func removeSelfTestPrefs() {
        UserDefaults.standard.removeObject(forKey: recentsKey)
        UserDefaults.standard.removeObject(forKey: themeModeKey)
    }

    // MARK: - copy actions: verify the whole path JS -> bridge -> NSPasteboard
    // with a scratch file whose bytes are known exactly.
    func runCopySelfTest() {
        let md = "# Copy check\n\n- one\n- two\n\n`references.md`\n"
        let path = selfTestDir() + "/copy-check.md"
        try? md.write(toFile: path, atomically: true, encoding: .utf8)
        active?.open(URL(fileURLWithPath: path))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.active?.eval("copyMarkdown(); true")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                let got = NSPasteboard.general.string(forType: .string) ?? ""
                debugLog("SELFTEST COPY_MD match=\(got == md) gotBytes=\(got.utf8.count) " +
                         "wantBytes=\(md.utf8.count) head=" +
                         String(got.prefix(40)).replacingOccurrences(of: "\n", with: "\\n"))
                self?.active?.eval("copyPath(); true")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    let p = NSPasteboard.general.string(forType: .string) ?? ""
                    debugLog("SELFTEST COPY_PATH match=\(p == path) value=\(p)")
                    // Scratch recents entry from open() — selftest key only.
                    self?.removeSelfTestPrefs()
                }
            }
        }
    }

    // MARK: - link editor: inspect -> edit -> unlink in the real WKWebView
    func runLinkSelfTest() {
        let path = selfTestDir() + "/link-check.md"
        try? "# Link check\n\nSee the [website roadmap](https://example.com/roadmap) for details.\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        active?.open(URL(fileURLWithPath: path))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.active?.eval("""
            (function(){
              const a = doc.querySelector('a');
              if (!a) { window.webkit.messageHandlers.native.postMessage({type:'log', text:'SELFTEST LINK no anchor'}); return; }
              const r = document.createRange(); r.selectNodeContents(a); r.collapse(true);
              const s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
              openLinkEditor({anchor:a});
              const prefill = document.querySelector('#linkUrl').value;
              const text = document.querySelector('#linkText').textContent;
              const heading = document.querySelector('#linkHeading').textContent;
              const shown = !document.querySelector('#linkBox').hidden &&
                            !document.querySelector('#linkUnlink').hidden;
              window.webkit.messageHandlers.native.postMessage({type:'log',
                text:'SELFTEST LINK prefill=' + prefill + ' text=' + text +
                     ' heading=' + heading + ' editorShown=' + shown});
              document.querySelector('#linkUrl').value = 'https://example.com/new-roadmap';
              document.querySelector('#linkApply').click();
              window.webkit.messageHandlers.native.postMessage({type:'log',
                text:'SELFTEST LINK afterApply=' + JSON.stringify(docToMarkdown())});
              const a2 = doc.querySelector('a');
              if (a2) {
                const r2 = document.createRange(); r2.selectNodeContents(a2); r2.collapse(true);
                const s2 = window.getSelection(); s2.removeAllRanges(); s2.addRange(r2);
                openLinkEditor({anchor:a2});
                document.querySelector('#linkUnlink').click();
              }
              window.webkit.messageHandlers.native.postMessage({type:'log',
                text:'SELFTEST LINK afterUnlink=' + JSON.stringify(docToMarkdown()) +
                     ' anchors=' + doc.querySelectorAll('a').length});
              clearTimeout(saveTimer);
            })(); true
            """)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.removeSelfTestPrefs()
            }
        }
    }

    // MARK: - editing-experience selftest (real WKWebView DOM)
    /* Direct DOM construction works even in a locked GUI session, unlike
       synthetic input events. This exercises the same functions the keystroke
       handlers call, inside the actual WKWebView that ships in the app. */
    func runEditingSelfTest() {
        /* A real WKWebView snapshot of the final selftest DOM (an empty bullet)
           lets us verify the ::marker is actually painted, not just that the
           DOM contains a placeholder. Only ever runs under --selftest. */
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let web = self?.active?.web else { return }
            let cfg = WKSnapshotConfiguration()
            cfg.rect = CGRect(x: 0, y: 0, width: 520, height: 150)
            web.takeSnapshot(with: cfg) { image, err in
                guard let img = image, let tiff = img.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else {
                    debugLog("SNAPSHOT failed \(err?.localizedDescription ?? "unknown")")
                    return
                }
                try? png.write(to: URL(fileURLWithPath: "/tmp/marko-wk-snapshot.png"))
                debugLog("SNAPSHOT ok")
            }
        }
        active?.eval("""
        (function(){
          const out = [];
          const caret = (n, off) => {
            const r = document.createRange(); r.setStart(n, off); r.collapse(true);
            const s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
          };
          // ## input rule
          doc.innerHTML = '';
          const p = document.createElement('p'); p.appendChild(document.createTextNode('##'));
          doc.appendChild(p); caret(p.firstChild, 2);
          const heading = tryInputRule();
          out.push('heading=' + heading + '/' + /<h2>/.test(doc.innerHTML));
          // Enter is deterministic
          doc.innerHTML = '<p>abc</p>'; caret(doc.firstChild.firstChild, 3);
          splitBlock();
          out.push('enter=' + JSON.stringify(doc.innerHTML) + '/' + JSON.stringify(docToMarkdown()));
          // Shift+Enter is one visible hard break
          doc.innerHTML = '<p>abcdef</p>'; caret(doc.firstChild.firstChild, 3);
          insertHardBreak();
          out.push('hard=' + /<br class="hard">/.test(doc.innerHTML) + '/' + JSON.stringify(docToMarkdown()));
          // Repeated list-item paste never accumulates whitespace
          doc.innerHTML = mdToHtml('- one\\n- two\\n');
          const li = doc.querySelector('li:last-child');
          caret(li.firstChild, li.firstChild.nodeValue.length);
          applyPaste('one\\ntwo'); applyPaste('one\\ntwo');
          const pasted = docToMarkdown();
          out.push('pasteNoBlank=' + !pasted.includes('\\n\\n') + '/' + JSON.stringify(pasted));
          // A deliberate 1. restart stays two lists after a render round trip
          out.push('restart=' + (mdToHtml('1. a\\n2. b\\n\\n1. x\\n').match(/<ol/g) || []).length);
          // A list typed below an existing one must stay separate AND keep the
          // caret inside its own <li>. It used to be merged, which dropped the
          // caret at the document start in WKWebView.
          doc.innerHTML = '<ul><li>one</li></ul><p>*</p>';
          caret(doc.querySelector('p').firstChild, 1);
          tryInputRule();
          const uls = doc.querySelectorAll('ul');
          const cs = window.getSelection();
          const cp = cs && cs.rangeCount && cs.anchorNode
            ? (cs.anchorNode.nodeType === 3 ? cs.anchorNode.parentNode : cs.anchorNode) : null;
          out.push('listBelow=' + uls.length + '/' +
            (cp && uls[1] && uls[1].contains(cp) ? 'caretInNew' : 'caretLost'));
          out.push('listBelowRT=' + (mdToHtml(docToMarkdown()).match(/<ul/g) || []).length);
          // Two lists back-to-back must be visually flush (no phantom gap).
          doc.innerHTML = mdToHtml('- a\\n\\n* b\\n');
          const twoUls = doc.querySelectorAll('ul');
          const listGap = twoUls.length === 2
            ? Math.round(twoUls[1].getBoundingClientRect().top - twoUls[0].getBoundingClientRect().bottom)
            : -999;
          out.push('listGap=' + listGap);
          // Whitespace-only <li> vs a non-breaking placeholder, in THIS WebView.
          const markerProbe = (txt) => {
            doc.innerHTML = '';
            const u = document.createElement('ul'), l = document.createElement('li');
            l.appendChild(document.createTextNode(txt)); u.appendChild(l); doc.appendChild(u);
            return Math.round(l.getBoundingClientRect().height) + '/' + getComputedStyle(l, '::marker').display;
          };
          out.push('markerPlain=' + markerProbe(' '));
          out.push('markerNbsp=' + markerProbe('\\u00a0'));
          // Control: the OLD state (plain collapsible space, no min-height).
          out.push('markerOld=' + (() => {
            doc.innerHTML = '';
            const u = document.createElement('ul'), l = document.createElement('li');
            l.appendChild(document.createTextNode(' '));
            l.style.minHeight = '0';
            u.appendChild(l); doc.appendChild(u);
            return Math.round(l.getBoundingClientRect().height) + '/' + getComputedStyle(l, '::marker').display;
          })());
          // A fresh input-rule list item must use the non-breaking placeholder.
          doc.innerHTML = '<p>-</p>'; caret(doc.querySelector('p').firstChild, 1);
          tryInputRule();
          const fli = doc.querySelector('li');
          out.push('freshLi=' + (fli && fli.firstChild ? fli.firstChild.nodeValue.charCodeAt(0) : 0) +
                   '/minH=' + (fli ? getComputedStyle(fli).minHeight : 'na'));
          // WebKit's execCommand('formatBlock') on a PARTIAL selection can
          // nest a block element inside a <p>: no Markdown representation.
          const fsrc = 'Dkljhefdlkfjlkfjc something';
          doc.innerHTML = '<p>' + fsrc + '</p>';
          const ft = doc.querySelector('p').firstChild, fk = fsrc.indexOf('something');
          const fr = document.createRange(); fr.setStart(ft, fk); fr.setEnd(ft, fk + 9);
          const fs = window.getSelection(); fs.removeAllRanges(); fs.addRange(fr);
          try { document.execCommand('formatBlock', false, '<h2>'); } catch(e) {}
          out.push('formatBlock=' + JSON.stringify(doc.innerHTML));
          // Matrix: which native editing operation can nest a block element
          // inside an inline container? Such DOM has no Markdown representation.
          const badOps = [];
          const hasNested = () => [...doc.querySelectorAll('p,div,h1,h2,h3,h4,h5,h6,ul,ol,pre,table,hr,blockquote')]
            .some(el => { let a = el.parentElement;
              while (a && a !== doc) {
                if (/^(P|DIV|H[1-6])$/.test(a.tagName)) return true;
                a = a.parentElement;
              }
              return false; });
          const hasForeign = () => hasNested() ||
            [...doc.querySelectorAll('font, span, [style]')].some(el => {
              if (/^(TH|TD)$/.test(el.tagName)) return false;
              if (el.classList && el.classList.contains('hardbreak')) return false;
              return true;
            });
          const trial = (label, setup, run) => {
            doc.innerHTML = setup;
            try { run(); } catch(e) {}
            // The app repairs this on every input event; verify every native
            // operation ends with a Markdown-representable structure.
            sanitizeBlockStructure();
            if (hasForeign()) badOps.push(label + ':' + doc.innerHTML);
          };
          const pick = (word) => {
            const tn = doc.querySelector('p') ? doc.querySelector('p').firstChild : null;
            if (!tn) return;
            const k = tn.nodeValue.indexOf(word);
            const rr = document.createRange(); rr.setStart(tn, k); rr.setEnd(tn, k + word.length);
            const ss = window.getSelection(); ss.removeAllRanges(); ss.addRange(rr);
          };
          trial('insertHTML-h2', '<p>Dkljhefdlkfjlkfjc something</p>', () => {
            pick('something'); document.execCommand('insertHTML', false, '<h2>something</h2>');
          });
          trial('insertHTML-blocks', '<p>alpha beta</p>', () => {
            pick('alpha beta'); document.execCommand('insertHTML', false, '<h2>H</h2><p>P</p>');
          });
          trial('insertHTML-nested', '<p>alpha</p>', () => {
            pick('alpha'); document.execCommand('insertHTML', false, '<p>text <h2>H</h2></p>');
          });
          trial('formatBlock-partial', '<p>alpha beta</p>', () => {
            pick('beta'); document.execCommand('formatBlock', false, '<h2>');
          });
          trial('deterministic-formatBlock', '<p>alpha beta</p>', () => {
            pick('beta'); formatBlock('h2');
          });
          trial('fake-heading-span', '<p>alpha beta</p>', () => {
            const pn = doc.querySelector('p'); pn.firstChild.nodeValue = 'alpha ';
            const sp = document.createElement('span');
            sp.style.cssText = 'font-size:21px;font-weight:700';
            sp.appendChild(document.createTextNode('beta'));
            pn.appendChild(sp);
          });
          trial('insertUL-in-heading', '<p>a</p><h2>b</h2>', () => {
            const hn = doc.querySelector('h2').firstChild;
            const rr = document.createRange(); rr.setStart(hn, 1); rr.collapse(true);
            const ss = window.getSelection(); ss.removeAllRanges(); ss.addRange(rr);
            document.execCommand('insertUnorderedList', false, null);
          });
          trial('insertText-newline-in-heading', '<h2>ab</h2>', () => {
            const hn = doc.querySelector('h2').firstChild;
            const rr = document.createRange(); rr.setStart(hn, 1); rr.collapse(true);
            const ss = window.getSelection(); ss.removeAllRanges(); ss.addRange(rr);
            document.execCommand('insertText', false, '\\n');
          });
          out.push('badOps=' + (badOps.length ? badOps.join('~') : 'none'));
          clearTimeout(saveTimer);
          window.webkit.messageHandlers.native.postMessage({type:'log',
            text:'SELFTEST EDIT ' + out.join(' | ')});
        })(); true
        """)
    }

    // MARK: - recent documents

    func recentPaths() -> [String] {
        (UserDefaults.standard.array(forKey: recentsKey) as? [String] ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
    }

    func noteRecent(_ u: URL) {
        var list = UserDefaults.standard.array(forKey: recentsKey) as? [String] ?? []
        if list.first == u.path { return }        // autosave must not churn the list
        list.removeAll { $0 == u.path }
        list.insert(u.path, at: 0)
        if list.count > recentsLimit { list = Array(list.prefix(recentsLimit)) }
        UserDefaults.standard.set(list, forKey: recentsKey)
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? String,
              FileManager.default.fileExists(atPath: p) else { return }
        reveal(URL(fileURLWithPath: p))
    }

    @objc func clearRecentMenu() {
        UserDefaults.standard.removeObject(forKey: recentsKey)
        menuNeedsUpdate(recentSubmenu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentSubmenu else { return }
        menu.removeAllItems()
        let paths = recentPaths()
        if paths.isEmpty {
            let empty = NSMenuItem(title: "No Recent Documents", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for p in paths {
                let item = NSMenuItem(title: URL(fileURLWithPath: p).lastPathComponent,
                                      action: #selector(openRecent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = p
                item.toolTip = p
                let icon = NSWorkspace.shared.icon(forFile: p)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecentMenu), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    // MARK: - settings (application menu, Cmd+,)

    @objc func showSettings() {
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            syncSettingsUI()
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 178),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        w.center()
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 178))

        let heading = NSTextField(labelWithString: "Appearance")
        heading.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        heading.frame = NSRect(x: 24, y: 132, width: 352, height: 20)
        v.addSubview(heading)

        let seg = NSSegmentedControl(frame: NSRect(x: 24, y: 98, width: 352, height: 26))
        seg.segmentCount = 3
        ["System", "Light", "Dark"].enumerated().forEach { seg.setLabel($1, forSegment: $0) }
        seg.trackingMode = .selectOne
        seg.target = self
        seg.action = #selector(themeSegmentChanged(_:))
        v.addSubview(seg)
        settingsSegment = seg

        let divider = NSBox(frame: NSRect(x: 24, y: 84, width: 352, height: 1))
        divider.boxType = .separator
        v.addSubview(divider)

        let help = NSTextField(labelWithString: "Follow your Mac’s appearance, or keep Marko always light or dark. Applies to every open document.")
        help.font = NSFont.systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.lineBreakMode = .byWordWrapping
        help.frame = NSRect(x: 24, y: 26, width: 352, height: 46)
        v.addSubview(help)

        w.contentView = v
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = w
        syncSettingsUI()
        debugLog("SETTINGS opened mode=\(themeMode)")
    }

    @objc func themeSegmentChanged(_ sender: NSSegmentedControl) {
        let modes = ["system", "light", "dark"]
        setThemeMode(modes.indices.contains(sender.selectedSegment) ? modes[sender.selectedSegment] : "system")
    }

    // MARK: - paste (Cmd+V / Edit > Paste)

    @objc func pasteEdit() {
        let pb = NSPasteboard.general
        let t = pb.string(forType: .string) ?? ""
        let h = pb.string(forType: NSPasteboard.PasteboardType(rawValue: "public.html")) ?? ""
        /* The HTML flavor preserves list structure on a copy/paste WITHIN Marko.
           JS converts it to Markdown; foreign markup is never injected into the
           live editor DOM. */
        active?.eval("window.Native.pasteHTML(\(jsLiteral(h))); Native.pasteText(\(jsLiteral(t))); true")
    }

    // MARK: - copy raw Markdown / file path (Edit > …, mirrors the toolbar)

    @objc func copyMarkdownEdit() { active?.eval("copyMarkdown(); true") }
    @objc func copyPathEdit()     { active?.eval("copyPath(); true") }
    @objc func editLink()         { active?.eval("openLinkEditor({focusUrl:true}); true") }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    func dirtyWindows() -> [MarkoWindow] { docs.filter { $0.window.isDocumentEdited } }

    /* Cmd+Q / Quit Marko does NOT consult windowShouldClose, so without this
       guard an edited document is silently discarded when the app quits. */
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = dirtyWindows()
        if dirty.isEmpty { return .terminateNow }
        let choice: CloseChoice
        if let injected = injectedQuitChoice {
            choice = injected
        } else {
            let a = NSAlert()
            a.messageText = dirty.count == 1
                ? "Save changes before quitting?"
                : "Save changes in \(dirty.count) documents before quitting?"
            a.informativeText = "Documents with unsaved changes will be lost if you don't save them."
            a.addButton(withTitle: "Save All")
            a.addButton(withTitle: "Discard Changes")
            a.addButton(withTitle: "Cancel")
            choice = MarkoWindow.closeChoice(for: a.runModal())
        }
        switch choice {
        case .cancel:  return .terminateCancel
        case .discard: return .terminateNow
        case .save:
            saveAllAndTerminate(dirty)
            return .terminateLater
        }
    }

    private func saveAllAndTerminate(_ windows: [MarkoWindow]) {
        let group = DispatchGroup()
        var allOK = true
        for w in windows {
            group.enter()
            w.markdownForSave { md in
                if w.currentURL != nil {
                    w.writeActive(markdown: md)
                    allOK = allOK && !w.window.isDocumentEdited
                    group.leave()
                } else {
                    w.saveAs(markdown: md) { ok in
                        allOK = allOK && ok
                        group.leave()
                    }
                }
            }
        }
        group.notify(queue: .main) {
            NSApp.reply(toApplicationShouldTerminate: allOK)
        }
    }

    // Finder "Open With" / double-click a .md file.
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        if docs.isEmpty { pendingOpenPaths.append(filename) }
        else { reveal(URL(fileURLWithPath: filename)) }
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        for f in filenames { _ = application(sender, openFile: f) }
        sender.reply(toOpenOrPrint: .success)
    }

    // MARK: - menu

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector?,
                     _ key: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = target
        menu.addItem(i)
    }

    func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        add(appMenu, "About Marko", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", target: NSApp)
        appMenu.addItem(.separator())
        // macOS convention: "Settings…" lives in the application menu, the one
        // immediately to the right of the system-owned Apple () menu.
        add(appMenu, "Settings…", #selector(showSettings), ",", target: self)
        appMenu.addItem(.separator())
        add(appMenu, "Hide Marko", #selector(NSApplication.hide(_:)), "h", target: NSApp)
        add(appMenu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp)
        add(appMenu, "Show All", #selector(NSApplication.unhideAllApplications(_:)), "", target: NSApp)
        appMenu.addItem(.separator())
        add(appMenu, "Quit Marko", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        add(fileMenu, "New", #selector(newDocument), "n", target: self)
        add(fileMenu, "Open…", #selector(openDocument), "o", target: self)
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentSubmenu = NSMenu(title: "Open Recent")
        recentSubmenu.delegate = self          // populated lazily via menuNeedsUpdate
        recentItem.submenu = recentSubmenu
        fileMenu.addItem(recentItem)
        fileMenu.addItem(.separator())
        add(fileMenu, "Save", #selector(saveDocument), "s", target: self)
        add(fileMenu, "Save As…", #selector(saveAsDocument), "s", [.command, .shift], target: self)
        add(fileMenu, "Reload from Disk", #selector(reloadDocument), "r", target: self)
        fileMenu.addItem(.separator())
        add(fileMenu, "Close", #selector(closeDocument), "w", target: self)
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        // Editor owns a snapshot history; native UndoManager can't see our edits.
        add(editMenu, "Undo", #selector(undoEdit), "z", target: self)
        add(editMenu, "Redo", #selector(redoEdit), "z", [.command, .shift], target: self)
        editMenu.addItem(.separator())
        add(editMenu, "Cut", #selector(NSText.cut(_:)), "x")
        add(editMenu, "Copy", #selector(NSText.copy(_:)), "c")
        // Whole-document copies. Rich text / plain text of a selection is
        // already handled by Copy above; these expose the raw Markdown and path.
        // Empty key equivalents: JS owns the actions, no shortcut to double-fire.
        add(editMenu, "Copy Markdown", #selector(copyMarkdownEdit), "", target: self)
        add(editMenu, "Copy File Path", #selector(copyPathEdit), "", target: self)
        // AppKit owns ⌘K: a key equivalent consumes the keystroke, so the JS
        // handler never sees it in the native app. The selector calls the same
        // editor directly.
        add(editMenu, "Edit Link…", #selector(editLink), "k", target: self)
        // Own Cmd+V: read the pasteboard here so the editor can turn a URL
        // pasted over a selection into a link. Targeting the first responder
        // would bypass that rule.
        add(editMenu, "Paste", #selector(pasteEdit), "v", target: self)
        add(editMenu, "Select All", #selector(NSText.selectAll(_:)), "a")
        editMenu.addItem(.separator())
        add(editMenu, "Bold", #selector(formatBold), "b", target: self)
        add(editMenu, "Italic", #selector(formatItalic), "i", target: self)
        editItem.submenu = editMenu
        main.addItem(editItem)

        // Block formatting needs its own menu: the selection bubble only appears
        // for a non-collapsed selection, but H1/H2/H3, lists, quote and code
        // block are normally applied with a bare caret.
        let fmtItem = NSMenuItem()
        let fmtMenu = NSMenu(title: "Format")
        let fmtPairs: [(String, String)] = [
            ("Heading 1", "h1"), ("Heading 2", "h2"), ("Heading 3", "h3"),
            ("Paragraph", "p"), ("Bullet List", "ul"), ("Numbered List", "ol"),
            ("Quote", "quote"), ("Code Block", "pre")
        ]
        for (title, act) in fmtPairs {
            let item = NSMenuItem(title: title, action: #selector(formatFromMenu(_:)),
                                 keyEquivalent: "")
            item.target = self
            item.representedObject = act
            fmtMenu.addItem(item)
        }
        fmtItem.submenu = fmtMenu
        main.addItem(fmtItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        add(viewMenu, "Toggle Light / Dark", #selector(toggleTheme), "d", target: self)
        // No key equivalents: shortcuts are handled in JS so clicks and
        // Cmd+/- never double-apply a step.
        add(viewMenu, "Zoom In", #selector(zoomInEdit), "", target: self)
        add(viewMenu, "Zoom Out", #selector(zoomOutEdit), "", target: self)
        add(viewMenu, "Actual Size", #selector(zoomResetEdit), "", target: self)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        // Setting NSApp.windowsMenu makes macOS append the open-window list,
        // so each document is individually selectable.
        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Window")
        add(winMenu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "", target: NSApp)
        winItem.submenu = winMenu
        main.addItem(winItem)
        NSApp.windowsMenu = winMenu

        NSApp.mainMenu = main
    }

    @objc func newDocument() { newWindow(with: nil) }

    // Open… fills the focused blank canvas instead of stacking a second window.
    func reveal(_ u: URL, in preferred: MarkoWindow? = nil) {
        let w = preferred ?? active
        if let w = w, w.canReuseBlank {
            debugLog("REVEAL reuse blank -> \(u.lastPathComponent)")
            w.open(u)
        } else {
            debugLog("REVEAL new window -> \(u.lastPathComponent)")
            newWindow(with: u)
        }
    }

    @objc func openDocument() {
        let target = active                 // capture BEFORE the sheet becomes key
        let p = NSOpenPanel()
        p.allowedFileTypes = ["md", "markdown"]
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.message = "Open a Markdown file"
        if let w = target?.window ?? active?.window {
            p.beginSheetModal(for: w) { [weak self] r in
                if r == .OK, let u = p.url { self?.reveal(u, in: target) }
            }
        } else if p.runModal() == .OK, let u = p.url { reveal(u, in: target) }
    }

    @objc func saveDocument()   { active?.saveDocument() }
    @objc func saveAsDocument() { active?.saveAsDocument() }
    @objc func reloadDocument() { active?.reload() }
    @objc func closeDocument()  { active?.closeDocument() }

    @objc func undoEdit()        { active?.eval("undo(); true;") }
    @objc func redoEdit()        { active?.eval("redo(); true;") }
    @objc func zoomInEdit()      { active?.eval("zoomIn(); true;") }
    @objc func zoomOutEdit()     { active?.eval("zoomOut(); true;") }
    @objc func zoomResetEdit()   { active?.eval("zoomReset(); true;") }
    @objc func formatFromMenu(_ sender: NSMenuItem) {
        guard let act = sender.representedObject as? String else { return }
        active?.eval("menuFormat('\(act)'); true")
    }
    @objc func formatBold()      { active?.formatBold() }
    @objc func formatItalic()    { active?.formatItalic() }
    @objc func toggleTheme()     { setThemeMode(resolvedTheme() == "dark" ? "light" : "dark") }

    func observeAppearance() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(themeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }
    @objc func themeChanged(_ n: Notification) {
        guard themeMode == "system" else { return }   // explicit Light/Dark ignores the system
        // The system appearance can lag the distributed notification by a tick.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.docs.forEach { $0.applyAppearance() }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
