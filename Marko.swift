import Cocoa
import WebKit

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
            case "zoom":
                if let z = d["level"] as? Double {
                    UserDefaults.standard.set(z, forKey: "MarkoZoomLevel")
                }
            case "log":     debugLog(String(describing: d["text"] ?? ""))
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
            eval("Native.markSaved(\(jsLiteral(u.path)), \(jsLiteral(text)))")
            debugLog("SWIFT WRITE OK: \(u.lastPathComponent) bytes=\(text.utf8.count)")
        } catch { alert("Save failed: \(error.localizedDescription)") }
    }

    func saveAs(markdown: String) {
        let p = NSSavePanel()
        p.allowedFileTypes = ["md"]
        p.nameFieldStringValue = currentURL?.lastPathComponent ?? "Untitled.md"
        p.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let u = p.url { self?.write(markdown, to: u) }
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
    func toggleTheme()  { eval("Native.setTheme(document.documentElement.dataset.theme==='dark'?'light':'dark')") }

    func applyAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        eval("Native.setTheme(\(jsLiteral(dark ? "dark" : "light")))")
    }

    // MARK: - close / dirty

    func windowShouldClose(_ s: NSWindow) -> Bool {
        if s.isDocumentEdited {
            let a = NSAlert()
            a.messageText = "Save changes before closing?"
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Discard")
            a.addButton(withTitle: "Cancel")
            switch a.runModal() {
            case .alertFirstButtonReturn: eval("window.__nativeSave()")
            case .alertSecondButtonReturn: s.isDocumentEdited = false
            default: return false
            }
        }
        return true
    }

    func windowWillClose(_ n: Notification) { onClose?() }
}

// MARK: - application coordinator

final class AppDelegate: NSObject, NSApplicationDelegate {
    var docs: [MarkoWindow] = []
    var pendingOpenPaths: [String] = []
    var selftest = false

    var active: MarkoWindow? {
        let key = NSApp.keyWindow
        return docs.first { $0.window === key } ?? docs.last
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Deterministic theme for screenshots / verification.
        if CommandLine.arguments.contains("--dark") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        selftest = CommandLine.arguments.contains("--selftest")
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
        debugLog("ARGS: \(CommandLine.arguments)\nMENUS:\n" + s)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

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
        add(appMenu, "Quit Marko", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        add(fileMenu, "New", #selector(newDocument), "n", target: self)
        add(fileMenu, "Open…", #selector(openDocument), "o", target: self)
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
        add(editMenu, "Paste", #selector(NSText.paste(_:)), "v")
        add(editMenu, "Select All", #selector(NSText.selectAll(_:)), "a")
        editMenu.addItem(.separator())
        add(editMenu, "Bold", #selector(formatBold), "b", target: self)
        add(editMenu, "Italic", #selector(formatItalic), "i", target: self)
        editItem.submenu = editMenu
        main.addItem(editItem)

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
    @objc func formatBold()      { active?.formatBold() }
    @objc func formatItalic()    { active?.formatItalic() }
    @objc func toggleTheme()     { docs.forEach { $0.toggleTheme() } }

    func observeAppearance() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(themeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }
    @objc func themeChanged(_ n: Notification) { docs.forEach { $0.applyAppearance() } }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
