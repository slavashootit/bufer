import BuferCore
import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: PanelModel
    let onPick: (Int, NSEvent.ModifierFlags) -> Void
    let menuFor: (ClipItem) -> NSMenu
    let dragItems: (ClipItem) -> [ClipItem]
    let perform: (PanelAction) -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(model: model, perform: perform)
            Divider()
            VStack(spacing: 0) {
                searchBar
                Divider()
                ZStack {
                    list
                    if model.previewing, let item = model.selected {
                        PreviewView(item: item)
                    }
                    if model.draft != nil {
                        DraftEditor(model: model, perform: perform)
                    }
                }
                if let notice = model.notice {
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(Brand.color)
                        Text(notice.text).font(.callout).lineLimit(1)
                        Spacer()
                        if let title = notice.actionTitle, let action = notice.action {
                            Button(title, action: action).controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                Divider()
                ActionBar(model: model, perform: perform)
            }
        }
        .frame(width: PanelController.size.width, height: PanelController.size.height)
        .background(.regularMaterial)
        .tint(Brand.color)
        .onAppear { searchFocused = true }
        .onChange(of: model.focusToken) { _, _ in searchFocused = true }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(model.searchPlaceholder, text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($searchFocused)
            if !model.marked.isEmpty {
                Text("позначено: \(model.marked.count)")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Brand.selection))
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var list: some View {
        if model.items.isEmpty {
            EmptyState(model: model, perform: perform)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    if model.gridColumns > 1 {
                        // Screenshots are told apart by looking, not reading: big tiles.
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: model.gridColumns),
                                  spacing: 8) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                                ImageTile(item: item, index: index,
                                          isSelected: index == model.selection,
                                          isMarked: model.isMarked(item))
                                    .id(item.id)
                                    .onAppear { model.loadMoreIfNeeded(after: index) }
                                    .overlay(DragClickArea(
                                        onClick: { flags in onPick(index, flags) },
                                        menu: { menuFor(item) },
                                        payload: { dragItems(item) }
                                    ))
                            }
                        }
                        .padding(10)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                                ClipRow(item: item, index: index,
                                        isSelected: index == model.selection,
                                        isMarked: model.isMarked(item))
                                    .id(item.id)
                                    .onAppear { model.loadMoreIfNeeded(after: index) }
                                    .overlay(DragClickArea(
                                        onClick: { flags in onPick(index, flags) },
                                        menu: { menuFor(item) },
                                        payload: { dragItems(item) }
                                    ))
                            }
                        }
                        .padding(6)
                    }
                }
                .onChange(of: model.selection) { _, newValue in
                    if model.items.indices.contains(newValue) {
                        proxy.scrollTo(model.items[newValue].id)
                    }
                }
            }
        }
    }
}

/// What an empty list says, and what to do about it.
private struct EmptyState: View {
    @ObservedObject var model: PanelModel
    let perform: (PanelAction) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            if !model.query.isEmpty {
                Text("Нічого не знайдено").foregroundStyle(.secondary)
                Text("Шукає й текст на скриншотах. Спробуй інше слово.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if model.scope == .snippets {
                Image(systemName: "star").font(.title).foregroundStyle(Brand.color)
                Text("Шаблони — тексти, які вставляєш часто").font(.headline)
                Text("Підпис, адреса, промпт. Підставляють \(Placeholders.help).")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button("Новий шаблон") { perform(.newSnippet) }
                    .buttonStyle(.borderedProminent)
            } else if model.scope == .pinned {
                Text("Закріплених поки нема").foregroundStyle(.secondary)
                Text("Закріплене не видаляється з часом: ⌘P на записі.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Тут поки порожньо").foregroundStyle(.secondary)
                Text("Скопіюй щось, і воно з'явиться тут.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }
}

// MARK: - Action bar

/// Labelled buttons for the selected item, so every action can be found without knowing the keys.
private struct ActionBar: View {
    @ObservedObject var model: PanelModel
    let perform: (PanelAction) -> Void

    var body: some View {
        // Full labels when they fit; otherwise the less used ones shrink to icons (names stay in the tooltip).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { content(compact: false) }
            HStack(spacing: 6) { content(compact: true) }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 40)
        .clipped()
    }

    @ViewBuilder private func content(compact: Bool) -> some View {
        if model.draft != nil {
            Text("Esc — скасувати · ⌘S — зберегти")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        } else if model.marked.count > 1 {
            BarButton("Вставити всі \(model.marked.count)", key: "↩", prominent: true) { perform(.paste(plain: false)) }
            BarButton("По черзі", symbol: "list.number",
                      help: "Кожне натискання \(model.queueShortcut) вставлятиме наступний запис") { perform(.startQueue) }
            BarButton("Скопіювати", symbol: "doc.on.doc", help: "⌘C: усі разом у буфер") { perform(.copy) }
            Spacer()
            BarButton("Зняти позначки", help: "Esc") { perform(.clearMarks) }
        } else if let item = model.selected {
            BarButton("Вставити", key: "↩", prominent: true) { perform(.paste(plain: false)) }
            if item.kind == .text {
                if !item.isSnippet {
                    BarButton("Простим текстом", help: "⌥↩: без шрифтів і кольорів") { perform(.paste(plain: true)) }
                }
                Menu {
                    ForEach(TextTransform.allCases, id: \.self) { transform in
                        Button(transform.title) { perform(.pasteAs(transform)) }
                    }
                } label: {
                    Label("Вставити як", systemImage: "wand.and.stars")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Змінити текст під час вставки")
                BarButton("Змінити", symbol: "pencil", help: "⌘E") { perform(.edit) }
            }
            Spacer()
            if item.isSnippet {
                BarButton("Новий шаблон", symbol: "plus", help: "⌘N") { perform(.newSnippet) }
            } else {
                BarButton(item.pinned ? "Відкріпити" : "Закріпити", symbol: item.pinned ? "pin.slash" : "pin",
                          help: "⌘P: закріплене не видаляється з часом", iconOnly: compact) { perform(.togglePin) }
            }
            BarButton("Видалити", symbol: "trash", help: "⌘⌫, повернути — ⌘Z", iconOnly: compact) { perform(.delete) }
        } else if model.scope == .snippets {
            Spacer()
            BarButton("Новий шаблон", symbol: "plus", help: "⌘N") { perform(.newSnippet) }
        } else {
            Text("⇧клік — позначити кілька · пробіл — перегляд · ⇥ — розділи")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }
}

private struct BarButton: View {
    let title: String
    var symbol: String?
    var key: String?
    var help: String?
    var prominent = false
    var iconOnly = false
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, key: String? = nil, help: String? = nil,
         prominent: Bool = false, iconOnly: Bool = false, action: @escaping () -> Void) {
        self.iconOnly = iconOnly && symbol != nil
        self.title = title
        self.symbol = symbol
        self.key = key
        self.help = help
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        let label = HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            if !iconOnly { Text(title).lineLimit(1) }
            if let key { Text(key).opacity(0.7) }
        }
        Group {
            if prominent {
                Button(action: action) { label }.buttonStyle(.borderedProminent)
            } else {
                Button(action: action) { label }.buttonStyle(.bordered)
            }
        }
        .help(iconOnly ? "\(title) — \(help ?? "")" : (help ?? key ?? title))
        .accessibilityLabel(title)
        .fixedSize()
    }
}

// MARK: - Editor

/// Changing a text before pasting it, or writing a template.
private struct DraftEditor: View {
    @ObservedObject var model: PanelModel
    let perform: (PanelAction) -> Void
    @FocusState private var textFocused: Bool

    private var title: Binding<String> {
        Binding(get: { model.draft?.title ?? "" }, set: { model.draft?.title = $0 })
    }
    private var text: Binding<String> {
        Binding(get: { model.draft?.text ?? "" }, set: { model.draft?.text = $0 })
    }

    var body: some View {
        let isSnippet = model.draft?.isSnippet ?? false
        VStack(alignment: .leading, spacing: 10) {
            Text(isSnippet ? (model.draft?.snippetID == nil ? "Новий шаблон" : "Шаблон") : "Змінити перед вставкою")
                .font(.headline)
            if isSnippet {
                TextField("Назва, наприклад «Підпис»", text: title)
                    .textFieldStyle(.roundedBorder)
            }
            TextEditor(text: text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .focused($textFocused)
            if isSnippet {
                Text("Під час вставки підставляються \(Placeholders.help.replacingOccurrences(of: " — підставляються під час вставки", with: "")).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Скасувати") { perform(.cancelEdit) }
                Spacer()
                if isSnippet {
                    Button("Вставити") { perform(.pasteEdit) }
                    Button("Зберегти шаблон") { perform(.saveEdit) }
                        .buttonStyle(.borderedProminent)
                        .help("⌘S або ⌘↩")
                } else {
                    Button("Зберегти в історії") { perform(.saveEdit) }.help("⌘S")
                    Button("Вставити") { perform(.pasteEdit) }
                        .buttonStyle(.borderedProminent)
                        .help("⌘↩")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .onAppear { textFocused = !isSnippet || !(model.draft?.text.isEmpty ?? true) }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var model: PanelModel
    let perform: (PanelAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            entries
            if model.queueLeft > 0 {
                Divider()
                QueueRow(model: model, perform: perform)
            }
            Divider()
            PauseRow(model: model, perform: perform)
            UpdateButton(updater: AppDelegate.updater)
            Divider()
            Button { perform(.settings) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape").frame(width: 16)
                    Text("Налаштування").lineLimit(1)
                    Spacer(minLength: 4)
                    Text("⌘,").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Bufer \(Updater.current)")
        }
        .frame(width: 200)
    }

    private var entries: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SidebarRow(title: "Усе", symbol: "tray.full", count: nil,
                           isSelected: model.scope == .all) { model.scope = .all }
                SidebarRow(title: "Закріплені", symbol: "pin", count: model.pinnedCount,
                           isSelected: model.scope == .pinned) { model.scope = .pinned }
                SidebarRow(title: "Шаблони", symbol: "star", count: model.snippetCount,
                           isSelected: model.scope == .snippets) { model.scope = .snippets }

                header("Типи")
                ForEach(ClipCategory.allCases, id: \.self) { category in
                    if let count = model.counts[category], count > 0 {
                        SidebarRow(title: category.title, symbol: category.symbol, count: count,
                                   isSelected: model.scope == .category(category)) {
                            model.scope = .category(category)
                        }
                    }
                }

                if !model.apps.isEmpty {
                    header("Програми")
                    ForEach(model.apps) { app in
                        SidebarRow(title: app.name, appID: app.id, count: app.count,
                                   isSelected: model.scope == .app(app.id)) {
                            model.scope = .app(app.id)
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 12)
            .padding(.leading, 8)
            .padding(.bottom, 2)
    }
}

/// Recording state with a way to pause it, in the panel itself: the menu bar icon may be hidden.
private struct PauseRow: View {
    @ObservedObject var model: PanelModel
    let perform: (PanelAction) -> Void

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        Group {
            if model.isPaused {
                Button { perform(.resume) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "pause.circle.fill").foregroundStyle(.orange).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Запис на паузі").lineLimit(1)
                            Text(model.pausedUntil.map { "до \(Self.time.string(from: $0)) · продовжити" } ?? "Натисни, щоб продовжити")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Продовжити запис")
            } else {
                HStack(spacing: 8) {
                    Circle().fill(Brand.color).frame(width: 8, height: 8).frame(width: 16)
                    Text("Запис іде").lineLimit(1)
                    Spacer(minLength: 4)
                    Menu("Пауза") {
                        Button("На 5 хвилин") { perform(.pause(minutes: 5)) }
                        Button("На 15 хвилин") { perform(.pause(minutes: 15)) }
                        Button("На годину") { perform(.pause(minutes: 60)) }
                        Divider()
                        Button("Доки не продовжу") { perform(.pause(minutes: nil)) }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Не записувати копіювання якийсь час, наприклад поки вводиш паролі")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// The paste queue: what is left and how to go on.
private struct QueueRow: View {
    @ObservedObject var model: PanelModel
    let perform: (PanelAction) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "list.number").foregroundStyle(Brand.color).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text("Черга: \(model.queueTotal - model.queueLeft + 1) з \(model.queueTotal)").lineLimit(1)
                Text("Наступне — \(model.queueShortcut)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { perform(.cancelQueue) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Скасувати чергу")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct SidebarRow: View {
    let title: String
    var symbol: String? = nil
    var appID: String? = nil
    let count: Int?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let appID {
                        AppIconView(bundleID: appID)
                    } else {
                        Image(systemName: symbol ?? "circle")
                            .foregroundStyle(isSelected ? Brand.color : .secondary)
                    }
                }
                .frame(width: 16, height: 16)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let count {
                    Text("\(count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Brand.selection : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rows

struct ClipRow: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let isMarked: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if item.isSnippet {
                    Image(systemName: "star.fill").foregroundStyle(Brand.color)
                } else {
                    AppIconView(bundleID: item.appID)
                }
            }
            .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 4) {
                content
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                if isMarked {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Brand.color)
                }
                if item.pinned {
                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(Brand.color)
                }
                if index < 9 {
                    Text("⌘\(index + 1)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Brand.selection : Color.clear)
        )
    }

    @ViewBuilder private var content: some View {
        if item.isSnippet {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title ?? "Шаблон").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(item.preview).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
        } else {
            switch item.category {
            case .color:
                HStack(spacing: 8) {
                    if let c = HexColor.parse(item.text ?? "") {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a))
                            .frame(width: 28, height: 18)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.4)))
                    }
                    Text(item.preview)
                        .font(.system(size: 13, design: .monospaced))
                }
            case .link:
                VStack(alignment: .leading, spacing: 2) {
                    if let title = item.linkTitle, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    Text(item.preview)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(nsColor: .linkColor))
                        .lineLimit(2)
                }
            case .image:
                let size = item.imagePath.flatMap(Thumbnails.pixelSize) ?? CGSize(width: 16, height: 9)
                let height = min(90, max(30, size.height))
                ThumbImage(path: item.imagePath)
                    .frame(width: min(360, height * size.width / max(1, size.height)), height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            case .files:
                Label(item.preview, systemImage: "doc.on.doc")
                    .font(.system(size: 13))
                    .lineLimit(2)
            case .text:
                Text(item.preview)
                    .font(.system(size: 13))
                    .lineLimit(3)
            }
        }
    }

    private var meta: String {
        var parts: [String] = []
        if item.isSnippet {
            parts.append("Шаблон")
            if Placeholders.hasPlaceholders(item.text ?? "") { parts.append("з підстановками") }
            return parts.joined(separator: " · ")
        }
        if let app = item.appName { parts.append(app) }
        switch item.kind {
        case .text:
            if item.category == .link,
               let host = URL(string: (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))?.host {
                parts.append(host)
            } else {
                parts.append("\((item.text ?? "").count) симв.")
            }
            if item.hasRichText { parts.append("з форматуванням") }
        case .image:
            if let size = item.imagePath.flatMap(Thumbnails.pixelSize) {
                parts.append("\(Int(size.width))×\(Int(size.height))")
            }
            if let ocr = item.ocr, !ocr.isEmpty { parts.append("є текст") }
        case .files:
            parts.append("файлів: \(item.files.count)")
        }
        parts.append(RelativeTime.string(item.created))
        return parts.joined(separator: " · ")
    }
}

enum RelativeTime {
    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "uk_UA")
        f.unitsStyle = .short
        return f
    }()

    static func string(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 30 ? "щойно" : formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// One screenshot in the pictures grid.
struct ImageTile: View {
    let item: ClipItem
    let index: Int
    let isSelected: Bool
    let isMarked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06))
                ThumbImage(path: item.imagePath)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(3)
                HStack(spacing: 4) {
                    if item.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Brand.color) }
                    if isMarked {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.color)
                    } else if index < 9 {
                        Text("⌘\(index + 1)").font(.caption2.monospacedDigit())
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Capsule().fill(.regularMaterial))
                .padding(5)
            }
            .frame(height: 104)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected || isMarked ? Brand.color : Color.clear, lineWidth: 2)
            )
            HStack(spacing: 5) {
                AppIconView(bundleID: item.appID).frame(width: 13, height: 13)
                Text(RelativeTime.string(item.created))
                if let ocr = item.ocr, !ocr.isEmpty { Text("· є текст") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(4)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isSelected)
    }
}

// MARK: - Preview

/// Full view of the selected item over the list (Space or ⌘Y).
struct PreviewView: View {
    let item: ClipItem
    @StateObject private var picture = PictureLoader()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.isSnippet ? (item.title ?? "Шаблон") : "Перегляд").font(.headline)
                Spacer()
                Text("пробіл або Esc — закрити")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch item.kind {
                    case .text:
                        if item.category == .link, let title = item.linkTitle, !title.isEmpty {
                            Text(title).font(.title3.weight(.semibold))
                        }
                        Text(item.text ?? "")
                            .font(.system(size: 13, design: item.category == .color ? .monospaced : .default))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .image:
                        if let image = picture.image ?? item.imagePath.flatMap({ Thumbnails.cached($0)?.image }) {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                        }
                        if let ocr = item.ocr, !ocr.isEmpty {
                            Text("Текст на картинці")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(ocr)
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .files:
                        ForEach(item.files, id: \.self) { path in
                            Text(path)
                                .font(.system(size: 13))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .task(id: item.id) {
            if item.kind == .image { await picture.preview(item.imagePath) }
        }
    }
}

// MARK: - Icons

struct AppIconView: View {
    let bundleID: String?

    var body: some View {
        if let icon = bundleID.flatMap(AppIcons.icon) {
            Image(nsImage: icon).resizable()
        } else {
            Image(systemName: "doc.on.clipboard").foregroundStyle(.secondary)
        }
    }
}

enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(_ bundleID: String) -> NSImage? {
        if let cached = cache.object(forKey: bundleID as NSString) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(icon, forKey: bundleID as NSString)
        return icon
    }
}

/// "Оновити до …" above Settings; hidden while Bufer is up to date.
struct UpdateButton: View {
    @ObservedObject var updater: Updater

    var body: some View {
        if let release = updater.available {
            Divider()
            Button(action: { updater.install() }) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Brand.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title(release.version)).fontWeight(.semibold)
                        if case .failed(let text) = updater.phase {
                            Text(text).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isInstalling)
        } else if let reason = updater.checkError {
            Divider()
            Button(action: { Task { await updater.check() } }) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Оновлення не перевірено").fontWeight(.semibold)
                        Text("Причина: \(reason). Натисни, щоб спробувати ще.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var isInstalling: Bool {
        if case .installing = updater.phase { return true }
        return false
    }

    private func title(_ version: String) -> String {
        if case .installing(let text) = updater.phase { return text }
        return "Оновити до \(version)"
    }
}
