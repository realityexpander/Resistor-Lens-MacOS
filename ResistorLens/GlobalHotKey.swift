import AppKit
import Carbon

/// One application event handler routes the two registered shortcuts by ID.
/// Carbon matches the complete modifier set, including Control.
final class GlobalHotKey {
    private struct Registration {
        let shortcut: ShortcutSpec
        let ref: EventHotKeyRef
    }
    private var entries: [ShortcutAction: Registration] = [:]
    private var eventHandler: EventHandlerRef?
    private var handlerStatus = OSStatus(eventNotHandledErr)
    private let perform: (ShortcutAction) -> Void

    init(perform: @escaping (ShortcutAction) -> Void) {
        self.perform = perform
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        handlerStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID(signature: 0, id: 0)
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr,
                  let action = ShortcutAction.fromEvent(signature: identifier.signature,
                                                        id: identifier.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let instance = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            guard instance.entries[action] != nil else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { [weak instance] in
                guard let instance, instance.entries[action] != nil else { return }
                instance.perform(action)
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    func isRegistered(_ action: ShortcutAction) -> Bool { entries[action] != nil }

    /// Suspend both shortcuts while the user is recording a replacement.
    func suspend() {
        for entry in entries.values { UnregisterEventHotKey(entry.ref) }
        entries.removeAll()
    }

    @discardableResult
    func register(_ shortcut: ShortcutSpec, for action: ShortcutAction) -> OSStatus {
        guard eventHandler != nil else { return handlerStatus }
        guard shortcut.isValid else { return OSStatus(paramErr) }
        if entries[action]?.shortcut == shortcut { return noErr }
        let mask = (shortcut.modifierBits & ShortcutSpec.shift != 0 ? UInt32(shiftKey) : 0) |
                   (shortcut.modifierBits & ShortcutSpec.option != 0 ? UInt32(optionKey) : 0) |
                   (shortcut.modifierBits & ShortcutSpec.control != 0 ? UInt32(controlKey) : 0) |
                   (shortcut.modifierBits & ShortcutSpec.command != 0 ? UInt32(cmdKey) : 0)
        let identifier = EventHotKeyID(signature: ShortcutAction.signature, id: action.rawValue)
        var proposedRef: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, mask, identifier,
                                         GetApplicationEventTarget(), 0, &proposedRef)
        guard status == noErr, let proposedRef else {
            return status == noErr ? OSStatus(eventNotHandledErr) : status
        }
        if let old = entries[action] { UnregisterEventHotKey(old.ref) }
        entries[action] = Registration(shortcut: shortcut, ref: proposedRef)
        return noErr
    }

    deinit {
        suspend()
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
