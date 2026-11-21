import AppKit
import Carbon.HIToolbox
import CrewbaseCore

/// A system-wide hotkey through Carbon's `RegisterEventHotKey`, which needs no Accessibility permission
/// and no extra dependency. The action runs on the main actor.
@MainActor
final class GlobalHotKey {
    static let spaceKeyCode = UInt32(kVK_Space)
    nonisolated private static let signature: OSType = 0x4342_4853 // "CBHS"
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextId: UInt32 = 1
    private static var handlerInstalled = false

    private var ref: EventHotKeyRef?
    private let id: UInt32
    /// The shortcut this registration was made for.
    private(set) var spec: HotKeySpec?
    /// The Carbon status of the registration (`noErr` when it worked).
    private(set) var status: OSStatus = noErr

    var isRegistered: Bool { ref != nil }

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags, action: @escaping () -> Void) {
        id = Self.nextId
        Self.nextId += 1
        Self.installHandler()
        Self.actions[id] = action
        var ref: EventHotKeyRef?
        status = RegisterEventHotKey(keyCode, Self.carbonModifiers(modifiers),
                                     EventHotKeyID(signature: Self.signature, id: id),
                                     GetApplicationEventTarget(), 0, &ref)
        self.ref = status == noErr ? ref : nil
        spec = HotKeySpec(keyCode: keyCode, key: "", command: modifiers.contains(.command),
                          option: modifiers.contains(.option), control: modifiers.contains(.control),
                          shift: modifiers.contains(.shift))
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
    }

    static func fire(_ id: UInt32) {
        actions[id]?()
    }

    private static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var value: UInt32 = 0
        if flags.contains(.command) { value |= UInt32(cmdKey) }
        if flags.contains(.option) { value |= UInt32(optionKey) }
        if flags.contains(.control) { value |= UInt32(controlKey) }
        if flags.contains(.shift) { value |= UInt32(shiftKey) }
        return value
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKey = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard result == noErr, hotKey.signature == GlobalHotKey.signature else { return result }
            let id = hotKey.id
            Task { @MainActor in GlobalHotKey.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// What Settings › Dock shows about the dock shortcut.
struct HotKeyState: Equatable {
    var registered = false
    /// Set when the last shortcut tried could not be registered.
    var failure: String?
    /// A macOS shortcut that uses the same keys (for ⌥⌘Space: Show Finder search window).
    var conflict: String?
}

extension HotKeySpec {
    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if option { flags.insert(.option) }
        if control { flags.insert(.control) }
        if shift { flags.insert(.shift) }
        return flags
    }

    /// A shortcut from a key press in the recorder; nil for a bare key or a modifier alone.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let key = Self.keyName(for: event) else { return nil }
        self.init(keyCode: UInt32(event.keyCode), key: key, command: flags.contains(.command),
                  option: flags.contains(.option), control: flags.contains(.control), shift: flags.contains(.shift))
        guard isValid else { return nil }
    }

    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "Home",
        kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3",
        kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12",
    ]

    private static func keyName(for event: NSEvent) -> String? {
        let code = Int(event.keyCode)
        if let name = named[code] { return name }
        if [kVK_Command, kVK_Shift, kVK_Option, kVK_Control, kVK_RightShift, kVK_RightOption, kVK_RightControl,
            kVK_RightCommand, kVK_Function, kVK_CapsLock, kVK_Escape].contains(code) { return nil }
        guard let chars = event.charactersIgnoringModifiers?.trimmingCharacters(in: .whitespacesAndNewlines),
              !chars.isEmpty else { return nil }
        return chars.uppercased()
    }
}

/// Reads macOS's own keyboard shortcuts (System Settings › Keyboard › Keyboard Shortcuts) to warn about
/// a dock shortcut the system already uses. Read-only.
enum SystemShortcuts {
    private static let names: [String: String] = [
        "64": String(localized: "Show Spotlight search"),
        "65": String(localized: "Show Finder search window"),
        "60": String(localized: "Select the previous input source"),
        "61": String(localized: "Select next source in Input menu"),
    ]

    /// The name of an enabled system shortcut with the same keys, if any.
    static func conflict(for spec: HotKeySpec) -> String? {
        var mask = 0
        if spec.shift { mask |= 1 << 17 }
        if spec.control { mask |= 1 << 18 }
        if spec.option { mask |= 1 << 19 }
        if spec.command { mask |= 1 << 20 }
        let stored = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        for (id, value) in stored {
            guard let entry = value as? [String: Any], (entry["enabled"] as? Bool ?? (entry["enabled"] as? Int == 1)),
                  let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int], params.count >= 3,
                  params[1] == Int(spec.keyCode), params[2] == mask else { continue }
            return names[id] ?? String(localized: "a macOS shortcut")
        }
        // Not stored means macOS's default, which uses ⌥⌘Space for the Finder search window.
        if stored["65"] == nil, spec == .default { return names["65"] }
        return nil
    }

    /// Opens System Settings › Keyboard (read the shortcuts there; Crewbase never changes them).
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
