import AppKit

@main
struct BuferMain {
    @MainActor static func main() {
        // Developer tool: `Bufer --glyph-sheet out.png` draws the menu bar icon states for review.
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--glyph-sheet" {
            MenuBarGlyph.writeSheet(to: args[2])
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Menu bar only: no Dock icon, no main menu.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
