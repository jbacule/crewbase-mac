import AppKit
import Carbon.HIToolbox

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
