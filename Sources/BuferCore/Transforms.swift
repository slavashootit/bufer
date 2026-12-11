import Foundation

/// Ways to change text while pasting it («Вставити як…»).
public enum TextTransform: String, CaseIterable, Sendable {
    case tidySpaces
    case oneLine
    case upper
    case lower
    case capitalized
    case cleanLink

    public var title: String {
        switch self {
        case .tidySpaces: return "Без зайвих пробілів"
        case .oneLine: return "Одним рядком"
        case .upper: return "ВЕЛИКИМИ ЛІТЕРАМИ"
        case .lower: return "малими літерами"
        case .capitalized: return "З Великої Кожне Слово"
        case .cleanLink: return "Посилання без міток стеження"
        }
    }

    public func apply(_ text: String) -> String {
        switch self {
        case .tidySpaces: return Self.tidy(text)
        case .oneLine:
            return text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        case .upper: return text.uppercased()
        case .lower: return text.lowercased()
        case .capitalized: return text.capitalized
        case .cleanLink: return Self.cleanLinks(in: text)
        }
    }

    /// Spaces and tabs collapse to one, lines are trimmed, runs of blank lines become one.
    static func tidy(_ text: String) -> String {
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
                .joined(separator: " ")
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Query parameters that only track where a click came from.
    static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "igshid", "mc_cid", "mc_eid",
        "_hsenc", "_hsmi", "si", "ref_src", "spm", "mkt_tok", "vero_id", "oly_enc_id", "oly_anon_id",
    ]

    static func isTracking(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix("utm_") || trackingParameters.contains(n)
    }

    /// Removes tracking parameters from every http(s) link in the text.
    public static func cleanLinks(in text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let start = rest.range(of: "http", options: .caseInsensitive) {
            result += rest[..<start.lowerBound]
            let tail = rest[start.lowerBound...]
            let end = tail.firstIndex(where: { $0.isWhitespace || "<>\"'«»".contains($0) }) ?? tail.endIndex
            result += cleanLink(String(tail[..<end]))
            rest = tail[end...]
        }
        return result + rest
    }

    static func cleanLink(_ link: String) -> String {
        guard var parts = URLComponents(string: link), let items = parts.queryItems,
              parts.scheme?.lowercased().hasPrefix("http") == true else { return link }
        let kept = items.filter { !isTracking($0.name) }
        guard kept.count != items.count else { return link }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.string ?? link
    }
}

/// Fills in a template's placeholders when it is pasted.
public enum Placeholders {
    public static let help = "{дата} · {час} · {буфер} — підставляються під час вставки"

    public static func fill(_ text: String, now: Date = Date(), clipboard: String? = nil,
                            locale: Locale = Locale(identifier: "uk_UA")) -> String {
        let date = DateFormatter()
        date.locale = locale
        date.dateFormat = "dd.MM.yyyy"
        let time = DateFormatter()
        time.locale = locale
        time.dateFormat = "HH:mm"
        return text
            .replacingOccurrences(of: "{дата}", with: date.string(from: now))
            .replacingOccurrences(of: "{час}", with: time.string(from: now))
            .replacingOccurrences(of: "{буфер}", with: clipboard ?? "")
    }

    public static func hasPlaceholders(_ text: String) -> Bool {
        ["{дата}", "{час}", "{буфер}"].contains { text.contains($0) }
    }
}

/// Words for the settings window.
public enum Words {
    /// "406 МБ", "1,2 ГБ".
    public static func bytes(_ count: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: count)
            .replacingOccurrences(of: "KB", with: "КБ")
            .replacingOccurrences(of: "MB", with: "МБ")
            .replacingOccurrences(of: "GB", with: "ГБ")
    }

    /// "4 дні", "1 день", "11 днів".
    public static func days(_ n: Int) -> String {
        let mod10 = n % 10, mod100 = n % 100
        let word: String
        if mod10 == 1 && mod100 != 11 { word = "день" }
        else if (2...4).contains(mod10) && !(12...14).contains(mod100) { word = "дні" }
        else { word = "днів" }
        return "\(n) \(word)"
    }
}
