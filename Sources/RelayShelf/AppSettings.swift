import Foundation

extension Notification.Name {
    static let relayShelfSettingsDidChange = Notification.Name("com.relayshelf.settingsDidChange")
}

/// Small, inspectable preference layer. Values are written only when the user
/// changes them in Settings; there is no network or telemetry component.
final class AppSettings {
    static let dwellChoices: [TimeInterval] = [0.4, 0.6, 0.8, 1.0, 1.2]

    private enum Key {
        static let shortcut = "shortcut"
        static let edgeGesturesEnabled = "edgeGesturesEnabled"
        static let dwellDuration = "dwellDuration"
    }

    private let defaults: UserDefaults

    private(set) var shortcut: ShortcutChoice
    private(set) var edgeGesturesEnabled: Bool
    private(set) var dwellDuration: TimeInterval

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.shortcut = ShortcutChoice(rawValue: defaults.string(forKey: Key.shortcut) ?? "")
            ?? .optionCommandR
        if defaults.object(forKey: Key.edgeGesturesEnabled) == nil {
            self.edgeGesturesEnabled = true
        } else {
            self.edgeGesturesEnabled = defaults.bool(forKey: Key.edgeGesturesEnabled)
        }
        let storedDwell = defaults.double(forKey: Key.dwellDuration)
        self.dwellDuration = AppSettings.dwellChoices.contains(storedDwell) ? storedDwell : 0.6
    }

    func setShortcut(_ value: ShortcutChoice) {
        guard shortcut != value else { return }
        shortcut = value
        defaults.set(value.rawValue, forKey: Key.shortcut)
        notify()
    }

    func setEdgeGesturesEnabled(_ value: Bool) {
        guard edgeGesturesEnabled != value else { return }
        edgeGesturesEnabled = value
        defaults.set(value, forKey: Key.edgeGesturesEnabled)
        notify()
    }

    func setDwellDuration(_ value: TimeInterval) {
        guard AppSettings.dwellChoices.contains(value), dwellDuration != value else { return }
        dwellDuration = value
        defaults.set(value, forKey: Key.dwellDuration)
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: .relayShelfSettingsDidChange, object: self)
    }
}
