import AppKit
import ApplicationServices

/// The macOS permission to control other apps: its name, its state and the way to it.
/// Shared by Dotork, Tray, Bufer and Shepit: the same file in each, keep the copies in step.
///
/// macOS 27.3 split the old Accessibility permission. Apps that press keys or move windows now belong to
/// System & App Protection Override, where people allow all apps or only chosen ones.
/// AXIsProcessTrusted() says yes to both, so on its own it cannot tell that a key press will go nowhere.
enum AppControl {
    enum Access: Equatable { case none, chosenApps, allApps }

    static var access: Access {
        let trusted = AXIsProcessTrusted()
        return resolve(trusted: trusted, allApps: trusted ? isTrusted(for: allAppsTarget) : nil)
    }

    /// `allApps` is nil where macOS has no such question (before 27.3): there the permission covers everything.
    static func resolve(trusted: Bool, allApps: Bool?) -> Access {
        guard trusted else { return .none }
        return allApps == false ? .chosenApps : .allApps
    }

    /// Whether the app with this bundle id is among those we may control.
    static func reaches(_ bundleID: String?) -> Bool {
        switch access {
        case .none: return false
        case .allApps: return true
        case .chosenApps: return bundleID.flatMap { isTrusted(for: $0 as CFString) } ?? false
        }
    }

    // MARK: System Settings

    /// Since 27.3 the app has to be added to the list by hand, and the system prompt no longer leads there.
    static var needsGuide: Bool { needsGuide(ProcessInfo.processInfo.operatingSystemVersion) }
    static func needsGuide(_ v: OperatingSystemVersion) -> Bool { (v.majorVersion, v.minorVersion) >= (27, 3) }

    /// What the setting is called in System Settings → Privacy & Security.
    static var settingName: (uk: String, en: String) { settingName(ProcessInfo.processInfo.operatingSystemVersion) }
    static func settingName(_ v: OperatingSystemVersion) -> (uk: String, en: String) {
        if needsGuide(v) { return ("Дозвіл на обхід захисту системи та програм", "System & App Protection Override") }
        if v.majorVersion == 27 { return ("Керування пристроями й доступ до даних", "Device Control and Data Access") }
        return ("Доступність", "Accessibility")
    }

    /// Opens the right list. The prompt puts the app into it (or among the recent requests).
    static func openSettings() {
        prompt()
        // On 27.3 this address opens System & App Protection Override, not the new Accessibility list.
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func prompt() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    // MARK: 27.3 constants, looked up at run time so the app builds with any SDK and runs on any macOS

    private static let targetKey = constant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allAppsTarget = constant("kAXTrustedCheckTargetAllApplications")

    private static func constant(_ name: String) -> CFString? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }   // RTLD_DEFAULT
        return symbol.load(as: Unmanaged<CFString>?.self)?.takeUnretainedValue()
    }

    private static func isTrusted(for target: CFString?) -> Bool? {
        guard let targetKey, let target else { return nil }
        return AXIsProcessTrustedWithOptions([targetKey: target] as CFDictionary)
    }
}
