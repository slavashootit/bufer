import AppKit
import BuferCore
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// State behind the settings window; every change is written to Prefs right away.
@MainActor
final class SettingsModel: ObservableObject {
    /// True while reload() copies Prefs in, so side effects do not fire.
    private var loading = false
    let store: Store

    init(store: Store) {
        self.store = store
    }

    @Published var launchAtLogin = false {
        didSet {
            guard !loading, launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchProblem = nil
            } catch {
                Log.info("launch at login failed: \(error)")
                launchProblem = "Не вийшло: \(error.localizedDescription). Додай Bufer у System Settings → General → Login Items."
            }
        }
    }
    @Published var launchProblem: String?
    @Published var panelAtCursor = true { didSet { if !loading { Prefs.panelAtCursor = panelAtCursor } } }
    @Published var showStatusIcon = true {
        didSet { if !loading { Prefs.showStatusIcon = showStatusIcon; onStatusIconChanged() } }
    }
    @Published var plainTextByDefault = false { didSet { if !loading { Prefs.plainTextByDefault = plainTextByDefault } } }
    @Published var recognizeText = true { didSet { if !loading { Prefs.recognizeText = recognizeText } } }
    @Published var fetchLinkTitles = true { didSet { if !loading { Prefs.fetchLinkTitles = fetchLinkTitles } } }
    @Published var historyLimit = 20_000 {
        didSet { if !loading { Prefs.historyLimit = historyLimit; onHistoryRulesChanged(); refreshStorage() } }
    }
    @Published var maxAgeDays = 0 {
        didSet { if !loading { Prefs.maxAgeDays = maxAgeDays; onHistoryRulesChanged(); refreshStorage() } }
    }
    @Published var imageMaxDays = 30 {
        didSet { if !loading { Prefs.imageMaxDays = imageMaxDays; onHistoryRulesChanged(); refreshStorage() } }
    }
    @Published var showShortcut = Shortcut.showDefault {
        didSet { if !loading { Prefs.showShortcut = showShortcut; onShortcutsChanged() } }
    }
    @Published var plainShortcut = Shortcut.plainDefault {
        didSet { if !loading { Prefs.plainShortcut = plainShortcut; onShortcutsChanged() } }
    }
    @Published var queueShortcut = Shortcut.queueDefault {
        didSet { if !loading { Prefs.queueShortcut = queueShortcut; onShortcutsChanged() } }
    }
    @Published var excludedApps: [String] = [] { didSet { if !loading { Prefs.excludedApps = excludedApps } } }
    /// Set by AppDelegate when a shortcut could not be registered.
    @Published var shortcutProblem: String?

    /// What the history holds now, in words.
    @Published private(set) var storageSummary = ""
    @Published private(set) var historySummary = ""

    var onHistoryRulesChanged: () -> Void = {}
    var onStatusIconChanged: () -> Void = {}
    var onShortcutsChanged: () -> Void = {}
    var onOpenDataFolder: () -> Void = {}
    var onClearHistory: () -> Void = {}
    var onClearImages: () -> Void = {}

    /// Re-read everything, e.g. after the context menu excluded an app.
    func reload() {
        loading = true
        defer { loading = false }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        panelAtCursor = Prefs.panelAtCursor
        showStatusIcon = Prefs.showStatusIcon
        plainTextByDefault = Prefs.plainTextByDefault
        recognizeText = Prefs.recognizeText
        fetchLinkTitles = Prefs.fetchLinkTitles
        historyLimit = Prefs.historyLimit
        maxAgeDays = Prefs.maxAgeDays
        imageMaxDays = Prefs.imageMaxDays
        showShortcut = Prefs.showShortcut
        plainShortcut = Prefs.plainShortcut
        queueShortcut = Prefs.queueShortcut
        excludedApps = Prefs.excludedApps
        refreshStorage()
    }

    func refreshStorage() {
        let size = store.storageBytes()
        let total = store.totalCount()
        var history = "В історії \(total) записів"
        if let oldest = store.oldestDate() {
            let days = max(1, Int(ceil(Date().timeIntervalSince(oldest) / 86_400)))
            history += " за \(Words.days(days))"
        }
        historySummary = history
        storageSummary = "Займає \(Words.bytes(size.images + size.database)): картинки \(Words.bytes(size.images)), "
            + "решта \(Words.bytes(size.database))"
    }

    func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Не записувати"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !excludedApps.contains(id) {
                excludedApps.append(id)
            }
        }
    }
}

@MainActor
final class SettingsWindowController {
    let model: SettingsModel
    private var window: NSWindow?

    init(model: SettingsModel) {
        self.model = model
    }

    #if BUFER_TEST
    func hideForTest() { window?.orderOut(nil) }
    func selectTabForTest(_ index: Int) {
        guard let host = window?.contentView else { return }
        func find(_ v: NSView) -> NSTabView? {
            if let t = v as? NSTabView { return t }
            for c in v.subviews { if let t = find(c) { return t } }
            return nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { find(host)?.selectTabViewItem(at: index) }
    }
    #endif

    func show() {
        model.reload()
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 580, height: 580),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Налаштування Bufer"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.center()
            self.window = window
        }
        // The panel hides the whole app when it closes; bring it back first.
        NSApp.unhide(nil)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Views

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView {
            GeneralSettings(model: model)
                .tabItem { Label("Загальні", systemImage: "gearshape") }
            ShortcutSettings(model: model)
                .tabItem { Label("Клавіші", systemImage: "keyboard") }
            HistorySettings(model: model)
                .tabItem { Label("Історія", systemImage: "clock") }
            ExclusionSettings(model: model)
                .tabItem { Label("Виключення", systemImage: "nosign") }
        }
        .padding(16)
        .frame(width: 580, height: 580)
        .tint(Brand.color)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Запускати при вході в систему", isOn: $model.launchAtLogin)
                if let problem = model.launchProblem {
                    Text(problem).font(.caption).foregroundStyle(Color.red)
                }
                Toggle("Показувати значок у рядку меню", isOn: $model.showStatusIcon)
                if !model.showStatusIcon {
                    Text("Пауза запису, шаблони й оновлення є у вікні історії. Налаштування відкриваються там же, ⌘, або повторним запуском Bufer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("Де показувати вікно історії", selection: $model.panelAtCursor) {
                    Text("Біля курсора").tag(true)
                    Text("По центру екрана").tag(false)
                }
            }
            Section {
                Toggle("Завжди вставляти простим текстом", isOn: $model.plainTextByDefault)
                Text("⌥ під час вставки робить навпаки.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Розпізнавати текст на картинках", isOn: $model.recognizeText)
                Text("Тоді пошук знаходить скриншоти за словами на них. Усе робиться на Маку.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Підтягувати назви посилань", isOn: $model.fetchLinkTitles)
                Text("Для назви Bufer звертається до сайту за кожним скопійованим посиланням.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Про Bufer") {
                AboutRow(updater: AppDelegate.updater)
            }
        }
        .formStyle(.grouped)
    }
}

/// Version and the update check, also reachable when the menu bar icon is hidden.
private struct AboutRow: View {
    @ObservedObject var updater: Updater

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Версія \(Updater.current)")
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let release = updater.available {
                Button("Оновити до \(release.version)") { updater.install() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Перевірити оновлення") { Task { await updater.check() } }
                    .disabled(updater.phase == .checking)
            }
        }
    }

    private var status: String {
        switch updater.phase {
        case .checking: return "Перевіряю…"
        case .installing(let text): return text
        case .failed(let reason): return "Не встановилось: \(reason)"
        case .upToDate: return "Це остання версія"
        default:
            if let reason = updater.checkError { return "Не вдалося перевірити: \(reason)" }
            return "Bufer перевіряє оновлення сам раз на 6 годин"
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            LabeledContent("Показати історію") {
                ShortcutRecorder(shortcut: $model.showShortcut)
            }
            LabeledContent("Вставити останнє простим текстом") {
                ShortcutRecorder(shortcut: $model.plainShortcut)
            }
            LabeledContent("Наступне з черги") {
                ShortcutRecorder(shortcut: $model.queueShortcut)
            }
            Text("Черга: познач кілька записів ⇧кліком і натисни «По черзі». Кожне натискання цього сполучення вставляє наступний. Діє лише поки черга не скінчилась.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let problem = model.shortcutProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(Color.red)
            }
            Text("Клацни сполучення й натисни нове. Потрібен хоча б один із ⌘ ⌃ ⌥. Esc скасовує.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Повернути стандартні") {
                model.showShortcut = .showDefault
                model.plainShortcut = .plainDefault
                model.queueShortcut = .queueDefault
            }
        }
        .formStyle(.grouped)
    }
}

private struct HistorySettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker("Скільки записів зберігати", selection: $model.historyLimit) {
                    Text("1 000").tag(1_000)
                    Text("5 000").tag(5_000)
                    Text("20 000").tag(20_000)
                    Text("50 000").tag(50_000)
                    Text("Без обмежень").tag(0)
                }
                Picker("Видаляти старіші за", selection: $model.maxAgeDays) {
                    Text("Ніколи").tag(0)
                    Text("1 день").tag(1)
                    Text("1 тиждень").tag(7)
                    Text("1 місяць").tag(30)
                    Text("3 місяці").tag(90)
                    Text("1 рік").tag(365)
                }
                Picker("Картинки зберігати", selection: $model.imageMaxDays) {
                    Text("1 тиждень").tag(7)
                    Text("1 місяць").tag(30)
                    Text("3 місяці").tag(90)
                    Text("Як решту історії").tag(0)
                }
                Text("Картинки займають найбільше місця. Закріплені записи й шаблони не видаляються ніколи.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.historySummary)
                    Text(model.storageSummary).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Відкрити теку з даними") { model.onOpenDataFolder() }
                    Spacer()
                    Button("Видалити картинки…") { model.onClearImages() }
                    Button("Очистити історію…") { model.onClearHistory() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ExclusionSettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                if model.excludedApps.isEmpty {
                    Text("Порожньо. Додай програму кнопкою нижче або правим кліком по її запису в історії.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.excludedApps, id: \.self) { id in
                    HStack(spacing: 8) {
                        AppIconView(bundleID: id)
                            .frame(width: 18, height: 18)
                        Text(Self.name(for: id))
                        Spacer()
                        Button {
                            model.excludedApps.removeAll { $0 == id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Копіювання з цих програм не записується")
            } footer: {
                Text("Паролі з 1Password, Bitwarden, Keychain і Passwords не записуються ніколи.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Додати програму…") { model.addExcludedApp() }
        }
        .formStyle(.grouped)
    }

    private static func name(for bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID
    }
}

/// Click, then press the new combination. Esc cancels.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    @StateObject private var recorder = KeyRecorder()

    var body: some View {
        Button(recorder.isRecording ? "Натисни сполучення…" : shortcut.label) {
            if recorder.isRecording {
                recorder.stop()
            } else {
                recorder.start { new in shortcut = new }
            }
        }
        .frame(minWidth: 150)
        .onDisappear { recorder.stop() }
    }
}

/// Listens for the next key press in the settings window.
@MainActor
final class KeyRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    private var monitor: Any?
    private var onRecord: ((Shortcut) -> Void)?

    func start(onRecord: @escaping (Shortcut) -> Void) {
        stop()
        self.onRecord = onRecord
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onRecord = nil
        isRecording = false
    }

    private func handle(_ event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            stop()
            return
        }
        if let new = Shortcut(event: event) {
            onRecord?(new)
            stop()
        }
    }
}
