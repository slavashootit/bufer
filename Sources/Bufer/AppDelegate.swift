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
    private var queueHotKey: HotKey?
    private var retentionTimer: Timer?
    private var statusItem: NSStatusItem!
    private var savesSinceCleanup = 0
    static let updater = Updater(.init(repo: "slavashootit/bufer", bundleID: "com.slava.bufer",
                                        // "Bufer Dev": every release zip must be signed with it.
                                        releaseCertificates: ["818cb35a846204786d9a005e23b523e61bb96fc3"], assetSuffix: ".zip"))

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            store = try Store()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Bufer не зміг відкрити базу історії"
            alert.informativeText = "Причина: \(error). Історія лежить у \(Store.defaultBaseURL.path). "
                + "Якщо там закінчилось місце, звільни його й запусти Bufer знову."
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
        panel.onPause = { [weak self] minutes in self?.pause(minutes: minutes) }
        panel.onResume = { [weak self] in self?.resume() }
        panel.onStartQueue = { [weak self] items in self?.startQueue(items) }
        panel.onCancelQueue = { [weak self] in self?.endQueue(finished: false) }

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
        askForAccessAtStart()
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
        let model = SettingsModel(store: store)
        model.onHistoryRulesChanged = { [weak self] in
            self?.applyRetention()
            self?.panel.model.reload()
        }
        model.onStatusIconChanged = { [weak self] in
            self?.statusItem.isVisible = Prefs.showStatusIcon
        }
        model.onShortcutsChanged = { [weak self] in
            self?.registerHotKeys(warnIfTaken: false)
        }
        model.onOpenDataFolder = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(self.store.baseURL)
        }
        model.onClearHistory = { [weak self] in self?.clearHistory(imagesOnly: false) }
        model.onClearImages = { [weak self] in self?.clearHistory(imagesOnly: true) }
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
        panel.model.queueShortcut = Prefs.queueShortcut.label
        if queueHotKey != nil { registerQueueHotKey() }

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

    // MARK: - Pause

    private var pauseTimer: Timer?

    /// Stops recording copies, for `minutes` or until resumed.
    private func pause(minutes: Int?) {
        monitor.isPaused = true
        pauseTimer?.invalidate()
        pauseTimer = nil
        var until: Date?
        if let minutes {
            until = Date().addingTimeInterval(Double(minutes) * 60)
            let timer = Timer(timeInterval: Double(minutes) * 60, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.resume() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pauseTimer = timer
        }
        panel.model.isPaused = true
        panel.model.pausedUntil = until
        refreshStatusIcon()
    }

    private func resume() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        monitor.isPaused = false
        panel.model.isPaused = false
        panel.model.pausedUntil = nil
        refreshStatusIcon()
    }

    func refreshStatusIcon() {
        let state: MenuBarGlyph.State
        if monitor.isPaused { state = .paused }
        else if !queue.isEmpty { state = .queue(queue.count) }
        else { state = .recording }
        statusItem?.button?.image = MenuBarGlyph.image(state)
    }

    // MARK: - Paste queue

    /// Items waiting to be pasted one by one with the queue shortcut, oldest first.
    private var queue: [ClipItem] = []

    private func startQueue(_ items: [ClipItem]) {
        queue = items.sorted { $0.created < $1.created }
        panel.model.queueTotal = queue.count
        panel.model.queueLeft = queue.count
        registerQueueHotKey()
        refreshStatusIcon()
        if queueHotKey?.isRegistered != true {
            let label = Prefs.queueShortcut.label
            endQueue(finished: false)
            showAlert("\(label) уже зайняте іншою програмою",
                      "Черга не запустилась. Вибери інше сполучення в налаштуваннях Bufer, вкладка «Клавіші».")
        }
    }

    private func registerQueueHotKey() {
        queueHotKey?.unregister()
        let shortcut = Prefs.queueShortcut
        // Fires on release so the held modifiers do not mix into the posted ⌘V.
        queueHotKey = HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, id: 3,
                             onPress: {}, onRelease: { [weak self] in self?.pasteNextFromQueue() })
    }

    private func pasteNextFromQueue() {
        guard !queue.isEmpty else { return endQueue(finished: true) }
        let next = queue.removeFirst()
        panel.model.queueLeft = queue.count
        execute(PasteRequest(items: [next], plain: Prefs.plainTextByDefault),
                target: NSWorkspace.shared.frontmostApplication)
        if queue.isEmpty { endQueue(finished: true) } else { refreshStatusIcon() }
    }

    private func endQueue(finished: Bool) {
        queue = []
        queueHotKey?.unregister()
        queueHotKey = nil
        panel.model.queueLeft = 0
        panel.model.queueTotal = 0
        refreshStatusIcon()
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
        var request = request
        // A template's placeholders are filled in now: {буфер} is what is on the clipboard before it.
        if request.textOverride == nil, request.items.count == 1, let item = request.items.first,
           item.isSnippet, let text = item.text {
            request.textOverride = Placeholders.fill(text, clipboard: NSPasteboard.general.string(forType: .string))
        }
        // Text together with pictures or files cannot go in one ⌘V: the app would take only one kind.
        // Paste the text first, then the pictures and files.
        let texts = request.items.filter { $0.kind == .text }
        let others = request.items.filter { $0.kind != .text }
        if request.textOverride == nil, request.pasteAfter, !request.plain, !texts.isEmpty, !others.isEmpty {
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
        Paster.write(request, store: store)
        monitor.skipCurrentChange()
        for item in request.items { store.touch(item.id) }
        guard request.pasteAfter else { return }
        let access = AppControl.access
        let front = target ?? NSWorkspace.shared.frontmostApplication
        let allowed = access == .allApps || AppControl.reaches(front?.bundleIdentifier)
        Log.info("paste \(request.items.count) item(s), plain \(request.plain), access \(access), allowed \(allowed), target \(target?.bundleIdentifier ?? "none")")
        // Without the permission the item is just copied; ⌘V by hand still works.
        guard allowed else {
            warnCannotPaste(into: access == .chosenApps ? front : nil)
            return
        }
        // The panel is already hidden and Bufer deactivated, so focus is on its way back
        // to the app you were typing in. Nudge it, then press ⌘V there as soon as it is in front.
        if NSApp.isActive { NSApp.hide(nil) }
        target?.activate(options: [])
        Paster.pasteWhenReady(into: target, then: done)
    }

    // MARK: - Alerts

    private var warnedCannotPaste: Set<String> = []

    /// Explains why the click only copied: once per launch, and once for each app left out of a limited permission.
    private func warnCannotPaste(into app: NSRunningApplication?) {
        guard warnedCannotPaste.insert(app?.bundleIdentifier ?? "").inserted else { return }
        let name = app?.localizedName ?? "цю програму"
        let why = app == nil
            ? "Для вставки по кліку Bufer потрібен дозвіл macOS. Поки що натисни ⌘V сам."
            : "Bufer дозволено вставляти лише у вибрані програми, а «\(name)» серед них немає. Поки що натисни ⌘V сам."
        showAccessGuide(title: "Запис скопійовано, але не вставлено", why: why, again: app != nil)
    }

    /// Before 27.3 macOS asks by itself. Since then it does not lead to the right list, so Bufer explains, once.
    private func askForAccessAtStart() {
        guard AppControl.access == .none else { return }
        guard AppControl.needsGuide else { return AppControl.prompt() }
        let explained = "explainedAccess"
        guard !UserDefaults.standard.bool(forKey: explained) else { return }
        UserDefaults.standard.set(true, forKey: explained)
        DispatchQueue.main.async { [weak self] in
            self?.showAccessGuide(title: "Дозволь Bufer вставляти по кліку",
                                  why: "Без дозволу macOS клік по запису лише копіює, а ⌘V натискаєш сам.", again: false)
        }
    }

    private func showAccessGuide(title: String, why: String, again: Bool) {
        let first = again
            ? "Вибери Bufer у списку, прибери його кнопкою «−» і додай знову кнопкою «+»."
            : "Натисни «+» і вибери Bufer. Якщо він уже в списку, спершу прибери його кнопкою «−»."
        let name = AppControl.settingName
        let steps = AppControl.needsGuide
            ? "Відкриється розділ «\(name.uk)» (\(name.en)).\n\n1. \(first)\n"
                + "2. Натисни «Обхід системних захистів» (Override System Protections), а не «Оберіть програми». "
                + "Якщо вибрати лише окремі програми, у решту Bufer не вставить.\n"
                + "3. Підтвердь попередження і введи пароль.\n\n"
                + "macOS так попереджає про кожну програму, що керує іншими. Bufer потрібно це лише для того, щоб натиснути ⌘V."
            : "Увімкни Bufer у розділі «\(name.uk)» (\(name.en)). "
                + "Якщо він уже в списку, прибери його кнопкою «−» і додай знову."
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = why + "\n\n" + steps
        alert.addButton(withTitle: "Відкрити параметри")
        alert.addButton(withTitle: "Пізніше")
        if alert.runModal() == .alertFirstButtonReturn { AppControl.openSettings() }
    }

    private func warnHotKeyTaken(_ label: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "\(label) уже зайняте іншою програмою"
        alert.informativeText = "Найчастіше це інший менеджер буфера (Pasta, PasteNow, Paste, Raycast). "
            + "Вимкни в ньому це сполучення або вибери інше в налаштуваннях Bufer. "
            + "Історію можна відкрити й з іконки в рядку меню."
        alert.addButton(withTitle: "Налаштування")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            settings.show()
        }
    }

    private func showAlert(_ title: String, _ text: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private func clearHistory(imagesOnly: Bool) {
        NSApp.activate()
        let alert = NSAlert()
        if imagesOnly {
            alert.messageText = "Видалити всі картинки з історії?"
            alert.informativeText = "Текст, посилання, файли й закріплені картинки залишаться. Повернути це не можна."
        } else {
            alert.messageText = "Очистити всю історію?"
            alert.informativeText = "Закріплені записи й шаблони залишаться. Повернути це не можна."
        }
        alert.addButton(withTitle: imagesOnly ? "Видалити картинки" : "Очистити")
        alert.addButton(withTitle: "Скасувати")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            imagesOnly ? store.clearImages() : store.clearUnpinned()
            Thumbnails.sweep(imagesFolder: store.imagesURL)
            panel.model.reload()
            settings.model.refreshStorage()
        }
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        refreshStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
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

    /// The whole menu is built each time it opens, so it always shows the current state.
    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        let target = NSWorkspace.shared.frontmostApplication

        let latest = store.fetch(query: "", scope: .all, limit: 5)
        if !latest.isEmpty {
            menu.addItem(.sectionHeader(title: "Останні — клік вставляє"))
            for clip in latest {
                menu.addItem(recentItem(clip, target: target))
            }
            menu.addItem(.separator())
        }

        menu.addItem(ActionMenuItem("Показати історію (\(Prefs.showShortcut.label))") { [weak self] in
            self?.panel.show()
        })
        if !queue.isEmpty {
            menu.addItem(ActionMenuItem("Черга: лишилось \(queue.count) · \(Prefs.queueShortcut.label) — наступне") {})
            menu.addItem(ActionMenuItem("Скасувати чергу") { [weak self] in self?.endQueue(finished: false) })
        }
        if monitor.isPaused {
            let until = panel.model.pausedUntil.map { " (до \(Self.clock.string(from: $0)))" } ?? ""
            menu.addItem(ActionMenuItem("Запис на паузі\(until) — продовжити", symbol: "play.fill") { [weak self] in
                self?.resume()
            })
        } else {
            let pauseMenu = NSMenu()
            for (title, minutes) in [("На 5 хвилин", 5), ("На 15 хвилин", 15), ("На годину", 60)] {
                pauseMenu.addItem(ActionMenuItem(title) { [weak self] in self?.pause(minutes: minutes) })
            }
            pauseMenu.addItem(.separator())
            pauseMenu.addItem(ActionMenuItem("Доки не продовжу") { [weak self] in self?.pause(minutes: nil) })
            let pauseItem = NSMenuItem(title: "Пауза запису", action: nil, keyEquivalent: "")
            pauseItem.image = NSImage(systemSymbolName: "pause", accessibilityDescription: nil)
            pauseItem.submenu = pauseMenu
            menu.addItem(pauseItem)
        }
        menu.addItem(.separator())

        addUpdateItems(to: menu)
        let settingsItem = item("Налаштування…", #selector(openSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        switch AppControl.access {
        case .none: menu.addItem(item("Дозволити вставку по кліку…", #selector(openAccessSettings)))
        case .chosenApps: menu.addItem(item("Дозволити вставку в усі програми…", #selector(openAccessSettings)))
        case .allApps: break
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Вийти з Bufer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Size of the picture box in front of every recent item, so their text lines up.
    private static let menuThumb = NSSize(width: 44, height: 28)

    private func recentItem(_ clip: ClipItem, target: NSRunningApplication?) -> NSMenuItem {
        let when = RelativeTime.string(clip.created)
        let title: String
        switch clip.kind {
        case .image:
            title = "Картинка · \(clip.appName ?? "") · \(when)"
        default:
            let line = clip.preview.replacingOccurrences(of: "\n", with: " ")
            title = (line.count > 44 ? String(line.prefix(44)) + "…" : line)
        }
        let entry = ActionMenuItem(title) { [weak self] in
            self?.execute(PasteRequest(items: [clip], plain: false), target: target)
        }
        if clip.kind != .image {
            entry.toolTip = [clip.appName, when].compactMap { $0 }.joined(separator: " · ")
        }
        let picture = clip.kind == .image ? clip.imagePath.flatMap(Thumbnails.quick) : nil
        entry.image = Self.menuBox(picture: picture, symbol: clip.category.symbol)
        return entry
    }

    /// A picture fitted into a fixed box, or a symbol centred in it.
    private static func menuBox(picture: NSImage?, symbol: String) -> NSImage {
        let box = menuThumb
        let image = NSImage(size: box, flipped: false) { rect in
            if let picture, picture.size.width > 0, picture.size.height > 0 {
                let scale = min(rect.width / picture.size.width, rect.height / picture.size.height)
                let size = NSSize(width: picture.size.width * scale, height: picture.size.height * scale)
                let frame = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                   width: size.width, height: size.height)
                NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3).addClip()
                picture.draw(in: frame)
            } else if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) {
                let tinted = NSImage(size: glyph.size, flipped: false) { r in
                    glyph.draw(in: r)
                    NSColor.secondaryLabelColor.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: NSRect(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2,
                                       width: glyph.size.width, height: glyph.size.height))
            }
            return true
        }
        return image
    }

    private func addUpdateItems(to menu: NSMenu) {
        let updater = Self.updater
        var problem: String?
        let title: String
        if let release = updater.available {
            if case .installing(let text) = updater.phase { title = text } else { title = "Оновити до \(release.version)" }
            if case .failed(let reason) = updater.phase { problem = reason }
        } else if let reason = updater.checkError {
            title = "Не вдалося перевірити оновлення. Спробувати ще"
            problem = "Причина: \(reason)"
        } else {
            title = updater.phase == .checking ? "Перевіряю оновлення…" : "Перевірити оновлення · \(Updater.current)"
        }
        let item = ActionMenuItem(title, symbol: updater.available != nil ? "arrow.down.circle" : nil) { [weak self] in
            self?.updateAction()
        }
        menu.addItem(item)
        if let problem {
            let reason = NSMenuItem(title: problem, action: nil, keyEquivalent: "")
            reason.isEnabled = false
            menu.addItem(reason)
        }
    }

    private func updateAction() {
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

    @objc private func openSettings() {
        settings.show()
    }

    @objc private func openAccessSettings() {
        guard AppControl.needsGuide else { return AppControl.openSettings() }
        let limited = AppControl.access == .chosenApps
        showAccessGuide(title: limited ? "Дозволь Bufer вставляти в усі програми" : "Дозволь Bufer вставляти по кліку",
                        why: limited ? "Зараз Bufer вставляє лише у вибрані програми." : "Без дозволу клік по запису лише копіює.",
                        again: limited)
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
        case cmd == "edit": panel.perform(.edit)
        case cmd == "newsnippet": panel.perform(.newSnippet)
        case cmd == "makesnippet": panel.perform(.makeSnippet)
        case cmd.hasPrefix("drafttext:"): m.draft?.text = String(cmd.dropFirst(10))
        case cmd.hasPrefix("drafttitle:"): m.draft?.title = String(cmd.dropFirst(11))
        case cmd == "savedraft": panel.perform(.saveEdit)
        case cmd.hasPrefix("snippet:"):
            let parts = cmd.dropFirst(8).split(separator: "|", maxSplits: 1).map(String.init)
            store.addSnippet(title: parts.first ?? "", text: parts.count > 1 ? parts[1] : "")
            m.reload()
        case cmd == "pause5": pause(minutes: 5)
        case cmd == "resume": resume()
        case cmd == "queue": startQueue(m.items.prefix(3).map { $0 })
        case cmd == "endqueue": endQueue(finished: false)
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
