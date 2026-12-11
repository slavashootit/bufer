import BuferCore
import AppKit
import Carbon.HIToolbox
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var store: Store!
    private var monitor: ClipboardMonitor!
    private var panel: PanelController!
    private var enricher: Enricher!
    private var settings: SettingsWindowController!
    private var showHotKey: HotKey?
    private var plainHotKey: HotKey?
    private var retentionTimer: Timer?
    private var statusItem: NSStatusItem!
    private var pauseItem: NSMenuItem!
    private var showItem: NSMenuItem?
    private var savesSinceCleanup = 0
    static let updater = Updater(.init(repo: "slavashootit/bufer", bundleID: "com.slava.bufer",
                                        // "Bufer Dev": every release zip must be signed with it.
                                        releaseCertificates: ["818cb35a846204786d9a005e23b523e61bb96fc3"], assetSuffix: ".zip"))
    private var updateItem: NSMenuItem!
    /// Why the last update check or install failed, under `updateItem`.
    private let updateReasonItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            store = try Store()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Bufer не зміг відкрити базу історії"
            alert.informativeText = String(describing: error)
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        Thumbnails.folder = store.baseURL.appendingPathComponent("thumbs", isDirectory: true)
        Thumbnails.sweep(imagesFolder: store.imagesURL)
        Prefs.migrateRetention()
        applyRetention()

        let model = PanelModel(store: store)
        panel = PanelController(model: model) { [weak self] request in
            guard let self else { return }
            self.execute(request, target: self.panel.targetApp)
        }
        panel.onOpenSettings = { [weak self] in self?.settings.show() }

        enricher = Enricher(store: store) { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.panel.model.reload()
        }

        monitor = ClipboardMonitor { [weak self] capture in
            self?.didCapture(capture)
        }
        monitor.start(interval: Prefs.pollInterval)

        setUpSettings()
        setUpStatusItem()
        registerHotKeys(warnIfTaken: true)
        _ = Paster.hasAccess(prompt: true)
        Self.updater.onInstallFailed = { [weak self] release, reason in
            self?.showUpdateProblem("Bufer \(release.version) не встановився", reason)
        }
        Self.updater.start()

        // Kadr's menu has an "Історія буфера" item that opens this panel.
        // Named after the bundle, so a test copy does not answer for the real Bufer.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name((Bundle.main.bundleIdentifier ?? "com.slava.bufer") + ".showPanel"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.show() }
        }

        #if BUFER_TEST
        TestHooks.install(self)
        LagMeter.start()
        #endif

        // Age-based cleanup also has to run while Bufer just sits in the menu bar.
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyRetention() }
        }
        RunLoop.main.add(timer, forMode: .common)
        retentionTimer = timer
    }

    // MARK: - Settings

    private func setUpSettings() {
        let model = SettingsModel()
        model.onHistoryRulesChanged = { [weak self] in
            self?.applyRetention()
            self?.panel.model.reload()
        }
        model.onStatusIconChanged = { [weak self] in
            self?.statusItem.isVisible = Prefs.showStatusIcon
        }
        model.onPollIntervalChanged = { [weak self] in
            self?.monitor.start(interval: Prefs.pollInterval)
        }
        model.onShortcutsChanged = { [weak self] in
            self?.registerHotKeys(warnIfTaken: false)
        }
        model.onOpenDataFolder = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(self.store.baseURL)
        }
        model.onClearHistory = { [weak self] in
            self?.clearHistory()
        }
        settings = SettingsWindowController(model: model)
    }

    /// Unpinned items beyond the limit or older than the max age are removed.
    private func applyRetention() {
        if Prefs.historyLimit > 0 {
            store.prune(keep: Prefs.historyLimit)
        }
        if Prefs.maxAgeDays > 0 {
            store.prune(olderThan: Date().addingTimeInterval(-Double(Prefs.maxAgeDays) * 86_400))
        }
        if Prefs.imageMaxDays > 0 {
            store.pruneImages(olderThan: Date().addingTimeInterval(-Double(Prefs.imageMaxDays) * 86_400))
        }
    }

    // MARK: - Hotkeys

    private func registerHotKeys(warnIfTaken: Bool) {
        showHotKey?.unregister()
        plainHotKey?.unregister()

        // Show: tap keeps the panel open (click pastes), hold keeps it open only while held.
        let show = Prefs.showShortcut
        showHotKey = HotKey(
            keyCode: show.keyCode, modifiers: show.modifiers, id: 1,
            onPress: { [weak self] in self?.hotKeyPressed() },
            onRelease: { [weak self] in self?.hotKeyReleased() }
        )
        // Plain paste of the latest item, no panel. Fires on release so the held
        // modifiers do not mix into the posted ⌘V.
        let plain = Prefs.plainShortcut
        plainHotKey = HotKey(
            keyCode: plain.keyCode, modifiers: plain.modifiers, id: 2,
            onPress: {},
            onRelease: { [weak self] in self?.pasteLatestPlain() }
        )

        var problems: [String] = []
        if showHotKey?.isRegistered != true {
            problems.append("\(show.label) уже зайняте іншою програмою")
        }
        if plainHotKey?.isRegistered != true {
            problems.append("\(plain.label) уже зайняте іншою програмою")
        }
        settings.model.shortcutProblem = problems.isEmpty ? nil : problems.joined(separator: "\n")
        showItem?.title = "Показати історію (\(show.label))"

        if warnIfTaken && showHotKey?.isRegistered != true {
            warnHotKeyTaken(show.label)
        }
    }

    /// Shorter than this counts as a tap, longer as a hold.
    private static let holdThreshold: TimeInterval = 0.35
    private var hotKeyPressDate: Date?

    private func hotKeyPressed() {
        // Key auto-repeat while holding sends extra presses: ignore them.
        guard hotKeyPressDate == nil else { return }
        if panel.isVisible {
            panel.hide()
            return
        }
        hotKeyPressDate = Date()
        panel.show()
        panel.model.hotKeyHeld = true
    }

    private func hotKeyReleased() {
        panel.model.hotKeyHeld = false
        guard let pressed = hotKeyPressDate else { return }
        hotKeyPressDate = nil
        if Date().timeIntervalSince(pressed) >= Self.holdThreshold {
            panel.hideWhenDragEnds()
        }
    }

    // MARK: - Capture and paste

    private func didCapture(_ capture: Capture) {
        guard let saved = store.save(capture) else { return }
        if saved.isNew {
            switch capture.category {
            case .image:
                if let path = saved.imagePath {
                    Thumbnails.prepare(path)
                    enricher.recognizeText(id: saved.id, imageURL: URL(fileURLWithPath: path))
                }
            case .link:
                if let text = capture.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let url = URL(string: text) {
                    enricher.fetchTitle(id: saved.id, url: url)
                }
            case .text, .files, .color:
                break
            }
        }
        if panel.isVisible { panel.model.reload() }
        savesSinceCleanup += 1
        if savesSinceCleanup >= 200 {
            savesSinceCleanup = 0
            applyRetention()
        }
    }

    private func pasteLatestPlain() {
        guard let latest = store.fetch(query: "", scope: .all, limit: 1).first else { return }
        execute(PasteRequest(items: [latest], plain: true),
                target: NSWorkspace.shared.frontmostApplication)
    }

    private func execute(_ request: PasteRequest, target: NSRunningApplication?) {
        // Text together with pictures or files cannot go in one ⌘V: the app would take only one kind.
        // Paste the text first, then the pictures and files.
        let texts = request.items.filter { $0.kind == .text }
        let others = request.items.filter { $0.kind != .text }
        if request.pasteAfter, !request.plain, !texts.isEmpty, !others.isEmpty {
            execute(PasteRequest(items: texts, plain: false), target: target) { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self?.execute(PasteRequest(items: others, plain: false), target: target)
                }
            }
            return
        }
        execute(request, target: target, then: {})
    }

    private func execute(_ request: PasteRequest, target: NSRunningApplication?, then done: @escaping () -> Void) {
        Paster.write(request.items, plain: request.plain, store: store)
        monitor.skipCurrentChange()
        for item in request.items { store.touch(item.id) }
        guard request.pasteAfter else { return }
        let trusted = Paster.hasAccess(prompt: false)
        Log.info("paste \(request.items.count) item(s), plain \(request.plain), accessibility \(trusted ? "yes" : "no"), target \(target?.bundleIdentifier ?? "none")")
        // Without Accessibility the item is just copied; ⌘V by hand still works.
        guard trusted else {
            warnNoAccessibility()
            return
        }
        // The panel is already hidden and Bufer deactivated, so focus is on its way back
        // to the app you were typing in. Nudge it, wait for the switch, then press ⌘V there.
        if NSApp.isActive { NSApp.hide(nil) }
        target?.activate(options: [])
        Paster.pasteWhenReady(into: target, then: done)
    }

    // MARK: - Alerts

    private var warnedNoAccessibility = false

    /// Once per launch: explain why the click only copied.
    private func warnNoAccessibility() {
        guard !warnedNoAccessibility else { return }
        warnedNoAccessibility = true
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Запис скопійовано, але не вставлено"
        alert.informativeText = "Для вставки по кліку Bufer потрібен дозвіл Accessibility. "
            + "Якщо Bufer уже є в списку, видали його кнопкою «−» і додай знову: "
            + "після перескладання macOS вважає його новою програмою. "
            + "Поки що натисни ⌘V сам."
        alert.addButton(withTitle: "Відкрити налаштування")
        alert.addButton(withTitle: "Пізніше")
        if alert.runModal() == .alertFirstButtonReturn {
            openAccessibilitySettings()
        }
    }

    private func warnHotKeyTaken(_ label: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "\(label) уже зайняте іншою програмою"
        alert.informativeText = "Найчастіше це інший менеджер буфера (Pasta, PasteNow, Paste, Raycast). "
            + "Вимкни в ньому це сполучення або вибери інше в налаштуваннях Bufer. "
            + "Історію можна відкрити й з іконки в меню-барі."
        alert.addButton(withTitle: "Налаштування")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            settings.show()
        }
    }

    private func clearHistory() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Очистити історію?"
        alert.informativeText = "Закріплені записи залишаться. Скасувати це не можна."
        alert.addButton(withTitle: "Очистити")
        alert.addButton(withTitle: "Скасувати")
        if alert.runModal() == .alertFirstButtonReturn {
            store.clearUnpinned()
            panel.model.reload()
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "doc.on.clipboard",
                                           accessibilityDescription: "Bufer")

        let menu = NSMenu()
        menu.delegate = self
        let show = item("Показати історію (\(Prefs.showShortcut.label))", #selector(showPanel))
        showItem = show
        menu.addItem(show)
        pauseItem = item("Пауза запису", #selector(togglePause))
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        updateItem = item("Перевірити оновлення", #selector(updateAction))
        menu.addItem(updateItem)
        updateReasonItem.isHidden = true
        menu.addItem(updateReasonItem)
        let settingsItem = item("Налаштування…", #selector(openSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        menu.addItem(item("Дозвіл на вставку (Accessibility)…", #selector(openAccessibilitySettings)))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Вийти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem.menu = menu
        statusItem.isVisible = Prefs.showStatusIcon
    }

    /// Launching Bufer again (Spotlight, Finder) opens settings: the way back in
    /// when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show()
        return true
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private static let recentTag = 7001

    /// The five latest items sit right in the menu: one click pastes into the app in front.
    @objc private func updateAction() {
        let updater = Self.updater
        if updater.available != nil {
            updater.install()
            return
        }
        // The menu closes on click: say so now if the check the user asked for fails.
        Task {
            await updater.check()
            if let reason = updater.checkError { showUpdateProblem("Не вдалося перевірити оновлення", "Причина: \(reason)") }
        }
    }

    private func showUpdateProblem(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }

    private func refreshUpdateItem() {
        let updater = Self.updater
        var problem: String?
        if let release = updater.available {
            switch updater.phase {
            case .installing(let text): updateItem.title = text
            default: updateItem.title = "⬆︎ Є оновлення — оновити до \(release.version)"
            }
            if case .failed(let reason) = updater.phase { problem = reason }
        } else if let reason = updater.checkError {
            updateItem.title = "⚠︎ Не вдалося перевірити оновлення. Спробувати ще"
            problem = "Причина: \(reason)"
        } else {
            updateItem.title = updater.phase == .checking ? "Перевіряю оновлення…" : "Перевірити оновлення · \(Updater.current)"
        }
        updateReasonItem.title = problem ?? ""
        updateReasonItem.isHidden = problem == nil
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshUpdateItem()
        pauseItem.state = monitor.isPaused ? .on : .off
        pauseItem.title = monitor.isPaused ? "Запис на паузі — продовжити" : "Пауза запису"
        for old in menu.items where old.tag == Self.recentTag { menu.removeItem(old) }
        let target = NSWorkspace.shared.frontmostApplication
        let latest = store.fetch(query: "", scope: .all, limit: 5)
        guard !latest.isEmpty else { return }
        var index = 0
        func insert(_ item: NSMenuItem) {
            item.tag = Self.recentTag
            menu.insertItem(item, at: index)
            index += 1
        }
        insert(.sectionHeader(title: "Останні — клік вставляє"))
        for clip in latest {
            let title: String
            switch clip.kind {
            case .image: title = "Знімок · \(clip.appName ?? "")"
            default:
                let line = clip.preview.replacingOccurrences(of: "\n", with: " ")
                title = line.count > 46 ? String(line.prefix(46)) + "…" : line
            }
            let entry = ActionMenuItem(title, symbol: clip.category.symbol) { [weak self] in
                self?.execute(PasteRequest(items: [clip], plain: false), target: target)
            }
            if clip.kind == .image, let thumb = clip.imagePath.flatMap(Thumbnails.quick)?.copy() as? NSImage {
                let size = thumb.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? CGSize(width: 3, height: 2)
                thumb.size = NSSize(width: 34 * size.width / max(1, size.height), height: 34)
                if thumb.size.width > 70 { thumb.size = NSSize(width: 70, height: 70 * size.height / max(1, size.width)) }
                entry.image = thumb
            }
            insert(entry)
        }
        insert(.separator())
    }

    @objc private func showPanel() {
        panel.show()
    }

    @objc private func openSettings() {
        settings.show()
    }

    @objc private func togglePause() {
        monitor.isPaused.toggle()
        statusItem.button?.appearsDisabled = monitor.isPaused
    }

    @objc private func openAccessibilitySettings() {
        _ = Paster.hasAccess(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    #if BUFER_TEST
    /// Commands for scripts/test-copy.sh. Test builds only.
    func runTestCommand(_ cmd: String) {
        let m = panel.model
        switch true {
        case cmd == "show": panel.show()
        case cmd == "hide": panel.hide(); settings.hideForTest()
        case cmd == "preview": m.previewing.toggle()
        case cmd == "down": m.move(m.gridColumns)
        case cmd == "mark": m.markSelected(); m.move(1); m.markSelected()
        case cmd == "delete": if let item = m.selected { m.delete(item) }
        case cmd == "undo": m.undoDelete()
        case cmd == "lag": LagMeter.report(to: store.baseURL)
        case cmd.hasPrefix("query:"): m.query = String(cmd.dropFirst(6))
        case cmd == "scope:all": m.scope = .all
        case cmd == "scope:pinned": m.scope = .pinned
        case cmd == "scope:snippets": m.scope = .snippets
        case cmd.hasPrefix("scope:cat:"): m.scope = .category(ClipCategory(rawValue: Int(cmd.dropFirst(10)) ?? 0) ?? .text)
        case cmd.hasPrefix("scope:app:"): m.scope = .app(String(cmd.dropFirst(10)))
        case cmd.hasPrefix("settings:"): settings.show(); settings.selectTabForTest(Int(cmd.dropFirst(9)) ?? 0)
        case cmd == "menu": statusItem.button?.performClick(nil)
        case cmd == "scrollend": m.selection = max(0, m.items.count - 1); m.loadMoreIfNeeded(after: m.selection)
        default: Log.info("unknown test command \(cmd)")
        }
    }
    #endif
}

#if BUFER_TEST
/// Longest time the main thread did not answer, measured from a background thread every 5 ms.
enum LagMeter {
    nonisolated(unsafe) private static var worst: TimeInterval = 0
    static func start() {
        Thread.detachNewThread {
            while true {
                let sent = Date()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                worst = max(worst, Date().timeIntervalSince(sent))
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }
    static func report(to folder: URL) {
        let line = "\(Int(worst * 1000))\n"
        if let h = try? FileHandle(forWritingTo: folder.appendingPathComponent("lag.txt")) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: folder.appendingPathComponent("lag.txt"), atomically: true, encoding: .utf8)
        }
        worst = 0
    }
}
#endif
