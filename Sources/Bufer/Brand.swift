import AppKit
import SwiftUI

/// Bufer's colour in the family of Голос (mint), Шепіт (orange), Розмова (violet) and Kadr (blue):
/// raspberry, in four roles. The app icon (assets/AppIcon.svg) uses the same values.
enum Brand {
    /// Key colour: selection, buttons, marks.
    static let key = NSColor(srgbRed: 0.957, green: 0.447, blue: 0.714, alpha: 1)      // #F472B6
    /// Light: text and glyphs on dark backgrounds.
    static let light = NSColor(srgbRed: 0.984, green: 0.812, blue: 0.910, alpha: 1)    // #FBCFE8
    /// Deep: the key colour on light backgrounds, where #F472B6 is too pale to read.
    static let deep = NSColor(srgbRed: 0.859, green: 0.153, blue: 0.467, alpha: 1)     // #DB2777

    /// Key colour that stays readable: pink in dark mode, deep pink in light mode.
    static let accent = NSColor(name: "BuferAccent") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? key : deep
    }

    static var color: Color { Color(nsColor: accent) }
    /// Fill behind the selected row.
    static var selection: Color { Color(nsColor: accent).opacity(0.24) }
}

/// The menu bar icon: the clipboard of the app icon, drawn in an 18-point box.
enum MenuBarGlyph {
    enum State { case recording, paused, queue(Int) }

    static func image(_ state: State) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            // A layer of its own, so the ring around the queue dot cuts the glyph and not the menu bar.
            NSGraphicsContext.current?.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { NSGraphicsContext.current?.cgContext.endTransparencyLayer() }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let color: NSColor
            if case .paused = state {
                color = dark ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0.45, alpha: 1)
            } else {
                color = dark ? Brand.key : Brand.deep
            }
            color.set()
            // Board
            let board = NSBezierPath(roundedRect: NSRect(x: 3.3, y: 3.2, width: 11.4, height: 13.6), xRadius: 2.6, yRadius: 2.6)
            board.lineWidth = 1.6
            board.stroke()
            // Clip on top
            NSBezierPath(roundedRect: NSRect(x: 6.2, y: 1.4, width: 5.6, height: 3.4), xRadius: 1.3, yRadius: 1.3).fill()
            switch state {
            case .paused:
                // Pause bars instead of text lines: nothing is being written down.
                NSBezierPath(roundedRect: NSRect(x: 6.4, y: 7.6, width: 1.8, height: 6), xRadius: 0.9, yRadius: 0.9).fill()
                NSBezierPath(roundedRect: NSRect(x: 9.8, y: 7.6, width: 1.8, height: 6), xRadius: 0.9, yRadius: 0.9).fill()
            case .recording, .queue:
                let lines = NSBezierPath()
                for (y, width) in [(8.4, 5.6), (11.2, 5.6), (14.0, 3.4)] {
                    lines.move(to: NSPoint(x: 6.2, y: y))
                    lines.line(to: NSPoint(x: 6.2 + width, y: y))
                }
                lines.lineWidth = 1.4
                lines.lineCapStyle = .round
                lines.stroke()
            }
            if case .queue = state {
                // A filled dot: a paste queue is waiting.
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                NSBezierPath(ovalIn: NSRect(x: 10.9, y: 10.5, width: 8.4, height: 8.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12.2, y: 11.8, width: 5.8, height: 5.8)).fill()
            }
            return true
        }
        image.isTemplate = false
        switch state {
        case .recording: image.accessibilityDescription = "Bufer"
        case .paused: image.accessibilityDescription = "Bufer на паузі"
        case .queue(let n): image.accessibilityDescription = "Bufer, у черзі \(n)"
        }
        return image
    }

    /// Developer tool: every state on a dark and a light strip, enlarged, for review.
    static func writeSheet(to path: String) {
        let states: [State] = [.recording, .paused, .queue(3)]
        let sheet = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { _ in
            let rows: [(NSColor, NSAppearance.Name)] = [(NSColor(white: 0.17, alpha: 1), .darkAqua),
                                                        (NSColor(white: 0.92, alpha: 1), .aqua)]
            for (row, (back, name)) in rows.enumerated() {
                back.setFill()
                NSRect(x: 0, y: row * 100, width: 300, height: 100).fill()
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    for (i, state) in states.enumerated() {
                        image(state).draw(in: NSRect(x: i * 100 + 14, y: row * 100 + 14, width: 72, height: 72))
                    }
                }
            }
            return true
        }
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
