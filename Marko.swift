import Cocoa
import WebKit

private func jsLiteral(_ s: String) -> String {
    let d = (try? JSONEncoder().encode(s)) ?? Data()
    return String(data: d, encoding: .utf8) ?? "\"\""
}

private func modDate(_ u: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
}

final class Bridge: NSObject, WKScriptMessageHandler {
    weak var app: AppDelegate?
    init(app: AppDelegate) { self.app = app }

    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let d = m.body as? [String: Any], let t = d["type"] as? String else { return }
        let markdown = d["markdown"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            guard let a = self?.app else { return }
            switch t {
            case "open":          a.openDocument()
            case "save":          a.writeActive(markdown: markdown)
            case "saveAs":        a.saveAs(markdown: markdown)
            case "reload":        a.reload()
            case "changed":       a.window?.isDocumentEdited = true
            case "zoom":
                if let z = d["level"] as? Double {
                    UserDefaults.standard.set(z, forKey: "MarkoZoomLevel")
                }
            case "log":
                let line = "\(Date()): \(d["text"] ?? "")\n"
                let path = "/tmp/marko-debug.log"
                let prior = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                try? (prior + line).write(toFile: path, atomically: true, encoding: .utf8)
            default: break
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var currentURL: URL?
    var openedModificationDate: Date?
    var launchPath: String?
    var selftest = false
    var webReady = false
    var pendingOpenPath: String?

    // MARK: - lifecycle
    func applicationDidFinishLaunching(_ n: Notification) {
        launchPath = CommandLine.arguments.dropFirst().first
            .flatMap { $0.hasPrefix("/") ? $0 : nil }
        selftest = CommandLine.arguments.contains("--selftest")
        buildMenu()
        buildWindow()
        loadHTML()
        observeAppearance()
        NSApp.activate(ignoringOtherApps: true)
        dumpMenus()
    }

    private func dumpMenus() {
        var s = ""
        NSApp.mainMenu?.items.forEach { mi in
            s += "[\(mi.title)] "
            mi.submenu?.items.forEach { sub in
                s += "{\(sub.title)=\(sub.keyEquivalent)} "
            }
            s += "\n"
        }
        let path = "/tmp/marko-debug.log"
        let prior = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (prior + "ARGS: \(CommandLine.arguments)\nMENUS:\n" + s + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // Finder "Open With" / double-click a .md file.
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        if webReady { open(URL(fileURLWithPath: filename)) }
        else { pendingOpenPath = filename }
        return true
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
        // The editor owns a snapshot history; native UndoManager does not see our
        // serialized edits, so route the menu through the same undo()/redo().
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
        // No key equivalents: the shortcuts are handled in JS so menu clicks and
        // Cmd+/- never double-apply a step.
        add(viewMenu, "Zoom In", #selector(zoomInEdit), "", target: self)
        add(viewMenu, "Zoom Out", #selector(zoomOutEdit), "", target: self)
        add(viewMenu, "Actual Size", #selector(zoomResetEdit), "", target: self)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        NSApp.mainMenu = main
    }

    // Menu Undo/Redo target the editor's own snapshot history, not WKWebView's
    // native UndoManager (which cannot see edits we serialize ourselves).
    @objc func undoEdit() { eval("undo(); true;") }
    @objc func redoEdit() { eval("redo(); true;") }

    @objc func zoomInEdit()     { eval("zoomIn(); true;") }
    @objc func zoomOutEdit()    { eval("zoomOut(); true;") }
    @objc func zoomResetEdit()  { eval("zoomReset(); true;") }

    // MARK: - window
    func buildWindow() {
        let r = NSRect(x: 0, y: 0, width: 1000, height: 720)
        window = NSWindow(contentRect: r,
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        window.title = "Marko"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .white
        window.isOpaque = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(Bridge(app: self), name: "native")
        web = WKWebView(frame: window.contentView!.bounds, configuration: cfg)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        window.contentView?.addSubview(web)
    }

    func loadHTML() {
        var html = ""
        if let u = Bundle.main.url(forResource: "index", withExtension: "html"),
           let s = try? String(contentsOf: u, encoding: .utf8) {
            html = s
        } else {
            let p = NSHomeDirectory() + "/Workspace/markdown-editor/index.html"
            html = (try? String(contentsOfFile: p, encoding: .utf8)) ?? "<h1>index.html missing</h1>"
        }
        html = html.replacingOccurrences(of: "__TOKEN__", with: "")
        web.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        applyAppearance()
        webReady = true
        // Restore the saved zoom after the inline script has defined window.Native.
        let savedZoom = UserDefaults.standard.object(forKey: "MarkoZoomLevel") as? Double ?? 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.eval("window.Native.setZoom(\(savedZoom)); true")
        }
        let first = pendingOpenPath ?? launchPath
        pendingOpenPath = nil
        launchPath = nil
        if let p = first {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.open(URL(fileURLWithPath: p))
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
              ' | winW=' + document.documentElement.clientWidth}); true
            """)
        }
        if selftest { scheduleSelfTest() }
    }

    // Deterministic native-path check: open -> edit -> save -> open another file.
    func scheduleSelfTest() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self = self else { return }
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard let self = self else { return }
            let p2 = NSHomeDirectory() + "/Workspace/markdown-editor/sample.md"
            self.open(URL(fileURLWithPath: p2))
            self.eval("window.webkit.messageHandlers.native.postMessage({type:'log', text:'SELFTEST second title=' + document.title}); true")
        }
    }

    // MARK: - eval helper
    func eval(_ js: String) {
        web.evaluateJavaScript(js) { _, err in
            if let e = err {
                let path = "/tmp/marko-debug.log"
                let prior = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                try? (prior + "JSERROR: \(e.localizedDescription)\n")
                    .write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    }

    // MARK: - file I/O
    @objc func openDocument() {
        let p = NSOpenPanel()
        p.allowedFileTypes = ["md", "markdown"]
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.message = "Open a Markdown file"
        p.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let u = p.url { self?.open(u) }
        }
    }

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

    @objc func saveDocument()  { eval("window.__nativeSave()") }
    @objc func saveAsDocument() { eval("window.__nativeSaveAs()") }
    @objc func reloadDocument() { reload() }
    @objc func closeDocument()  { window.performClose(nil) }

    func writeActive(markdown: String) {
        guard let u = currentURL else { saveAs(markdown: markdown); return }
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
            eval("Native.markSaved()")
            let path = "/tmp/marko-debug.log"
            let prior = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            try? (prior + "SWIFT WRITE OK: \(u.lastPathComponent) bytes=\(text.utf8.count)\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            alert("Save failed: \(error.localizedDescription)")
        }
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
    @objc func formatBold()   { eval("(function(){doc.focus();fmt('bold');markChanged();})()") }
    @objc func formatItalic() { eval("(function(){doc.focus();fmt('italic');markChanged();})()") }
    @objc func toggleTheme()  { eval("Native.setTheme(document.documentElement.dataset.theme==='dark'?'light':'dark')") }

    func applyAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        eval("Native.setTheme(\(jsLiteral(dark ? "dark" : "light")))")
    }
    func observeAppearance() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(themeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }
    @objc func themeChanged(_ n: Notification) { applyAppearance() }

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
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
