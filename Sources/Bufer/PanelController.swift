import BuferCore
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Floating panel that can take keyboard focus for the search field.
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PanelModel: ObservableObject {
    @Published var query = "" {
        // Typing only changes the list; sidebar counts stay as they are.
        didSet { if query != oldValue { selection = 0; reloadItems() } }
    }
    @Published var scope: ClipScope = .all {
        didSet { if scope != oldValue { selection = 0; reload() } }
    }
    @Published private(set) var items: [ClipItem] = []
    @Published var selection = 0
    /// Items picked with ⇧-click, in the order they were picked.
    @Published var marked: [ClipItem] = []
    @Published var previewing = false
    /// Bumped on every show so the view re-focuses the search field.
    @Published var focusToken = 0
    @Published private(set) var apps: [AppGroup] = []
    @Published private(set) var counts: [ClipCategory: Int] = [:]
    @Published private(set) var pinnedCount = 0
    /// A short message over the footer, optionally with an action such as «Повернути».
    struct Notice: Identifiable {
        let id = UUID()
        let text: String
        var actionTitle: String?
        var action: (() -> Void)?
    }
    @Published var notice: Notice?
    private var noticeTimer: Timer?
    /// The last deleted item, for «Повернути» and ⌘Z.
    private var removed: RemovedItem?

    func show(_ notice: Notice) {
        self.notice = notice
        noticeTimer?.invalidate()
        noticeTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.notice = nil }
        }
    }

    /// ⌘⇧V is physically held, so ⇧ in clicks and arrows comes from the hotkey, not the user.
    var hotKeyHeld = false

    let store: Store

    init(store: Store) {
        self.store = store
    }

    /// The image section shows a grid; everything else is a one-column list.
    var gridColumns: Int { scope == .category(.image) ? 3 : 1 }

    var selected: ClipItem? {
        items.indices.contains(selection) ? items[selection] : nil
    }

    var searchPlaceholder: String {
        switch scope {
        case .all: return "Пошук"
        case .pinned: return "Пошук у закріплених"
        case .snippets: return "Пошук у шаблонах"
        case .category(let category): return "Пошук: \(category.title.lowercased())"
        case .app(let id): return "Пошук у \(apps.first { $0.id == id }?.name ?? "програмі")"
        }
    }

    /// Sidebar entries in display order, for ⇥ / ⇧⇥ cycling.
    var scopes: [ClipScope] {
        let categories = ClipCategory.allCases
            .filter { (counts[$0] ?? 0) > 0 }
            .map { ClipScope.category($0) }
        return [ClipScope.all, ClipScope.pinned] + categories + apps.map { ClipScope.app($0.id) }
    }

    private static let pageSize = 300
    /// False once the last page came back short: everything is loaded.
    private var hasMore = true

    func reload() {
        // Keep as many rows as were already scrolled into, so a capture does not cut the list back.
        let wanted = max(Self.pageSize, items.count)
        items = store.fetch(query: query, scope: scope, limit: wanted)
        hasMore = items.count == wanted
        reloadSidebar()
        if selection >= items.count { selection = max(0, items.count - 1) }
        if items.isEmpty { previewing = false }
    }

    func reloadItems() {
        items = store.fetch(query: query, scope: scope, limit: Self.pageSize)
        hasMore = items.count == Self.pageSize
        if selection >= items.count { selection = max(0, items.count - 1) }
        if items.isEmpty { previewing = false }
    }

    private func reloadSidebar() {
        apps = store.apps()
        counts = store.categoryCounts()
        pinnedCount = store.pinnedCount()
    }

    /// Next page when the list is scrolled to its end.
    func loadMoreIfNeeded(after index: Int) {
        guard hasMore, index >= items.count - 20 else { return }
        let page = store.fetch(query: query, scope: scope, limit: Self.pageSize, offset: items.count)
        hasMore = page.count == Self.pageSize
        let known = Set(items.map(\.id))
        items += page.filter { !known.contains($0.id) }
    }

    func reset() {
        items = []
        query = ""
        scope = .all
        selection = 0
        marked = []
        previewing = false
        reload()
        focusToken += 1
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selection = min(max(selection + delta, 0), items.count - 1)
    }

    func cycleScope(_ delta: Int) {
        let list = scopes
        guard !list.isEmpty else { return }
        let index = list.firstIndex(of: scope) ?? 0
        scope = list[(index + delta + list.count) % list.count]
    }

    func isMarked(_ item: ClipItem) -> Bool {
        marked.contains { $0.id == item.id }
    }

    func toggleMark(_ item: ClipItem) {
        if let index = marked.firstIndex(where: { $0.id == item.id }) {
            marked.remove(at: index)
        } else {
            marked.append(item)
        }
    }

    func markSelected() {
        if let item = selected, !isMarked(item) { marked.append(item) }
    }

    func togglePin(_ item: ClipItem) {
        store.setPinned(item.id, !item.pinned)
        reload()
    }

    /// Deletes with a way back: «Повернути» in the notice or ⌘Z while the panel is open.
    func delete(_ item: ClipItem) {
        if removed != nil { store.emptyTrash() }
        removed = store.takeOut(item.id)
        marked.removeAll { $0.id == item.id }
        reload()
        show(Notice(text: "Запис видалено", actionTitle: "Повернути ⌘Z") { [weak self] in self?.undoDelete() })
    }

    func undoDelete() {
        guard let removed else { return }
        store.putBack(removed)
        self.removed = nil
        notice = nil
        reload()
    }

    /// The panel closed: deleted items can no longer come back.
    func forgetRemoved() {
        guard removed != nil else { return }
        removed = nil
        store.emptyTrash()
        notice = nil
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    let model: PanelModel
    private let panel: Panel
    private let onPaste: (PasteRequest) -> Void
    private var keyMonitor: Any?
    /// ⌘, inside the panel.
    var onOpenSettings: () -> Void = {}

    init(model: PanelModel, onPaste: @escaping (PasteRequest) -> Void) {
        self.model = model
        self.onPaste = onPaste
        panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isMovableByWindowBackground = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: PanelView(
            model: model,
            onPick: { [weak self] index, flags in self?.handleClick(at: index, flags: flags) },
            menuFor: { [weak self] item in self?.contextMenu(for: item) ?? NSMenu() },
            dragItems: { [weak self] item in self?.dragItems(for: item) ?? [item] },
            onSettings: { [weak self] in
                self?.hide()
                self?.onOpenSettings()
            }
        ))

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleKey(event) ?? false }
            return handled ? nil : event
        }
    }

    var isVisible: Bool { panel.isVisible }

    /// App that was frontmost when the panel opened: the paste target.
    private(set) var targetApp: NSRunningApplication?

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
            targetApp = front
        }
        model.reset()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let size = panel.frame.size
        var origin = NSPoint(x: mouse.x - 20, y: mouse.y - size.height - 12)
        if !Prefs.panelAtCursor, let visible = screen?.visibleFrame {
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        }
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        panel.setFrameOrigin(origin)
        // Bufer becomes the active app while the panel is open. When it hides again,
        // macOS hands focus back to the previous app's window and text cursor,
        // which a non-activating panel alone does not reliably do.
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    private var isHiding = false

    func hide() {
        // orderOut triggers windowDidResignKey, which calls hide() again.
        guard !isHiding else { return }
        isHiding = true
        defer { isHiding = false }
        dragWaitTimer?.invalidate()
        dragWaitTimer = nil
        panel.orderOut(nil)
        model.forgetRemoved()
        // Return focus to the app you came from (no-op if you already clicked elsewhere).
        if NSApp.isActive { NSApp.hide(nil) }
    }

    private var dragWaitTimer: Timer?

    /// Hides now, or after the mouse button is released if an item is being dragged,
    /// so a drag started from the panel can still be dropped.
    func hideWhenDragEnds() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            hide()
            return
        }
        dragWaitTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.hide()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWaitTimer = timer
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    // MARK: - Actions

    /// ⌥ flips the "plain text by default" setting for this paste.
    private func wantsPlain(_ flags: NSEvent.ModifierFlags) -> Bool {
        Prefs.plainTextByDefault != flags.contains(.option)
    }

    private func paste(_ items: [ClipItem], plain: Bool, pasteAfter: Bool = true) {
        guard !items.isEmpty else { return }
        model.marked = []
        hide()
        onPaste(PasteRequest(items: items, plain: plain, pasteAfter: pasteAfter))
    }

    /// Marked items if any, otherwise the selected one.
    private var chosenItems: [ClipItem] {
        if !model.marked.isEmpty { return model.marked }
        return model.selected.map { [$0] } ?? []
    }

    private func handleClick(at index: Int, flags: NSEvent.ModifierFlags) {
        guard model.items.indices.contains(index) else { return }
        let item = model.items[index]
        if flags.contains(.shift) && !model.hotKeyHeld {
            model.selection = index
            model.toggleMark(item)
            return
        }
        paste([item], plain: wantsPlain(flags))
    }

    private func dragItems(for item: ClipItem) -> [ClipItem] {
        model.isMarked(item) ? model.marked : [item]
    }

    private func contextMenu(for item: ClipItem) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("Вставити", symbol: "arrow.down.doc") { [weak self] in
            self?.paste([item], plain: false)
        })
        if item.kind == .text {
            menu.addItem(ActionMenuItem("Вставити простим текстом", symbol: "textformat") { [weak self] in
                self?.paste([item], plain: true)
            })
        }
        menu.addItem(ActionMenuItem("Скопіювати", symbol: "doc.on.doc") { [weak self] in
            self?.paste([item], plain: false, pasteAfter: false)
        })
        menu.addItem(ActionMenuItem("Переглянути", symbol: "eye") { [weak self] in
            guard let self, let index = self.model.items.firstIndex(where: { $0.id == item.id }) else { return }
            self.model.selection = index
            self.model.previewing = true
        })
        menu.addItem(ActionMenuItem(item.pinned ? "Відкріпити" : "Закріпити", symbol: "pin") { [weak self] in
            self?.model.togglePin(item)
        })
        if item.category == .link,
           let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: text) {
            menu.addItem(ActionMenuItem("Відкрити посилання", symbol: "safari") { [weak self] in
                self?.hide()
                NSWorkspace.shared.open(url)
            })
        }
        let fileURLs: [URL]
        switch item.kind {
        case .image: fileURLs = item.imagePath.map { [URL(fileURLWithPath: $0)] } ?? []
        case .files: fileURLs = item.files.map { URL(fileURLWithPath: $0) }
        case .text: fileURLs = []
        }
        if !fileURLs.isEmpty {
            menu.addItem(ActionMenuItem("Показати у Finder", symbol: "folder") { [weak self] in
                self?.hide()
                NSWorkspace.shared.activateFileViewerSelecting(fileURLs)
            })
        }
        menu.addItem(.separator())
        if let appID = item.appID {
            let name = item.appName ?? appID
            menu.addItem(ActionMenuItem("Не записувати з «\(name)»", symbol: "nosign") { [weak self] in
                guard !Prefs.excludedApps.contains(appID) else { return }
                Prefs.excludedApps.append(appID)
                self?.model.show(.init(text: "Копіювання з «\(name)» більше не записується", actionTitle: "Повернути") {
                    Prefs.excludedApps.removeAll { $0 == appID }
                    self?.model.notice = nil
                })
            })
        }
        menu.addItem(ActionMenuItem("Видалити", symbol: "trash") { [weak self] in
            self?.model.delete(item)
        })
        return menu
    }

    /// Returns true when the key was consumed; everything else goes to the search field.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard panel.isKeyWindow else { return false }
        let flags = event.modifierFlags
        let command = flags.contains(.command)
        let shift = flags.contains(.shift) && !model.hotKeyHeld

        switch Int(event.keyCode) {
        case kVK_Escape:
            if model.previewing {
                model.previewing = false
            } else if !model.marked.isEmpty {
                model.marked = []
            } else {
                hide()
            }
        case kVK_DownArrow:
            if shift { model.markSelected() }
            model.move(model.gridColumns)
            if shift { model.markSelected() }
        case kVK_UpArrow:
            if shift { model.markSelected() }
            model.move(-model.gridColumns)
            if shift { model.markSelected() }
        case kVK_RightArrow where model.gridColumns > 1 && model.query.isEmpty:
            if shift { model.markSelected() }
            model.move(1)
            if shift { model.markSelected() }
        case kVK_LeftArrow where model.gridColumns > 1 && model.query.isEmpty:
            if shift { model.markSelected() }
            model.move(-1)
            if shift { model.markSelected() }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            paste(chosenItems, plain: wantsPlain(flags))
        case kVK_Tab:
            model.cycleScope(flags.contains(.shift) ? -1 : 1)
        case kVK_Space where model.query.isEmpty && !command:
            model.previewing.toggle()
        case kVK_ANSI_Y where command:
            model.previewing.toggle()
        case kVK_ANSI_C where command && model.query.isEmpty:
            paste(chosenItems, plain: false, pasteAfter: false)
        case kVK_ANSI_Comma where command:
            hide()
            onOpenSettings()
        case kVK_ANSI_P where command:
            if let item = model.selected { model.togglePin(item) }
        case kVK_Delete where command && model.query.isEmpty:
            // With text in the search field ⌘⌫ edits the search, as in any text field.
            if let item = model.selected { model.delete(item) }
        case kVK_ANSI_Z where command && !flags.contains(.shift) && model.query.isEmpty:
            model.undoDelete()
        default:
            // ⌘1…⌘9 pastes the n-th visible item.
            if command, let chars = event.charactersIgnoringModifiers,
               let n = Int(chars), (1...9).contains(n), model.items.indices.contains(n - 1) {
                paste([model.items[n - 1]], plain: wantsPlain(flags))
                return true
            }
            return false
        }
        return true
    }
}
