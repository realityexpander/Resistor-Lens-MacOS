import AppKit
import Carbon

/// One application event handler routes the activation and temporary radar keys.
/// Carbon matches the complete modifier set, including Control.
final class GlobalHotKey {
    private struct Registration {
        let shortcut: ShortcutSpec
        let ref: EventHotKeyRef
    }
    private var escapes: [EventHotKeyRef] = []
    private var space: EventHotKeyRef?
    var cancelRadar: (() -> Void)?
    var continueRadar: (() -> Void)?

    /// Only claim Space while showing a reading. In hold mode, plain Space
    /// stays available to the foreground app even if the modifiers are released.
    @discardableResult
    func enableSpace(_ enable: Bool, holdingModifiers: Bool = false) -> Bool {
        guard enable else {
            if let space { UnregisterEventHotKey(space) }
            space = nil
            return false
        }
        guard eventHandler != nil else { return false }
        if space != nil { return true }
        let key = EventHotKeyID(signature: ShortcutAction.signature, id: 11)
        let flags = holdingModifiers ? UInt32(shiftKey | optionKey) : 0
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(kVK_Space), flags, key, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return false }
        space = ref
        return true
    }

    /// Acquire only while the radar has an active gesture, including hold-key mode.
    func enableEscape(_ enable: Bool) {
        if !enable {
            for ref in escapes { UnregisterEventHotKey(ref) }
            escapes.removeAll()
        } else if escapes.isEmpty {
            let key = EventHotKeyID(signature: ShortcutAction.signature, id: 10)
            for flags in [UInt32(0), UInt32(shiftKey | optionKey)] {
                var ref: EventHotKeyRef?
                if RegisterEventHotKey(UInt32(kVK_Escape), flags, key, GetApplicationEventTarget(), 0, &ref) == noErr,
                   let ref { escapes.append(ref) }
            }
        }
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
            guard status == noErr, identifier.signature == ShortcutAction.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let instance = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            if identifier.id == 10 {
                DispatchQueue.main.async { [weak instance] in instance?.cancelRadar?() }
                return noErr
            }
            if identifier.id == 11 {
                DispatchQueue.main.async { [weak instance] in
                    guard let instance, instance.space != nil else { return }
                    instance.continueRadar?()
                }
                return noErr
            }
            guard let action = ShortcutAction.fromEvent(signature: identifier.signature, id: identifier.id),
                  instance.entries[action] != nil else {
                return OSStatus(eventNotHandledErr)
            }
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
        enableSpace(false)
        enableEscape(false)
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
