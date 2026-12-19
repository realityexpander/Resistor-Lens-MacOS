import Foundation

@main
struct ShortcutSmokeTests {
    static func main() {
        let initial = ShortcutSpec.default
        let hover = ShortcutSpec.hoverDefault
        assert(hover.isValid && hover.displayName == "⌃⇧⌥R")
        assert(hover != initial && hover.keyCode == initial.keyCode)
        assert(hover.modifierBits == (initial.modifierBits | ShortcutSpec.control))
        assert(ShortcutSpec.resolvedHover(saved: nil, read: initial) == hover)
        assert(ShortcutSpec.resolvedHover(saved: nil, read: hover) == initial)
        assert(ShortcutSpec.resolvedHover(saved: initial, read: initial) == hover)
        let custom = ShortcutSpec(keyCode: 18, modifierBits: ShortcutSpec.control | ShortcutSpec.command)
        assert(ShortcutSpec.resolvedHover(saved: custom, read: initial) == custom)
        for action in ShortcutAction.allCases {
            assert(ShortcutAction.fromEvent(signature: ShortcutAction.signature, id: action.rawValue) == action)
            assert(ShortcutAction.fromEvent(signature: 0, id: action.rawValue) == nil)
        }
        assert(ShortcutAction.fromEvent(signature: ShortcutAction.signature, id: 0) == nil)
        print("PASS independent manual and hover routing, shortcut defaults and upgrade conflicts")
        assert(initial.isValid)
        assert(initial.displayName == "⇧⌥R")
        assert(ShortcutSpec(keyCode: 15, modifierBits: ShortcutSpec.command | ShortcutSpec.option).displayName == "⌥⌘R")
        assert(ShortcutSpec(keyCode: 18, modifierBits: ShortcutSpec.control | ShortcutSpec.shift).displayName == "⌃⇧1")
        assert(!ShortcutSpec(keyCode: 15, modifierBits: ShortcutSpec.command).isValid)
        assert(!ShortcutSpec(keyCode: 53, modifierBits: ShortcutSpec.command | ShortcutSpec.option).isValid)
        assert(!ShortcutSpec(keyCode: 15, modifierBits: 255).isValid)
        for key in ShortcutSpec.keyNames.keys {
            let shortcut = ShortcutSpec(keyCode: key, modifierBits: ShortcutSpec.shift | ShortcutSpec.option)
            assert(shortcut.isValid, "Rejected key code \(key)")
            let bytes = try! JSONEncoder().encode(shortcut)
            assert(try! JSONDecoder().decode(ShortcutSpec.self, from: bytes) == shortcut)
        }
        print("PASS shortcut validation, display labels, default, and persistent-value serialization")
    }
}
