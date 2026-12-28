import AppKit
import Carbon.HIToolbox

struct Shortcut: Equatable {
    let id: String, label: String, menuKey: String
    let keyCode: Int
    let carbon: Int
    let menuModifiers: NSEvent.ModifierFlags

    static let all = [
        Shortcut(id: "opt-s", label: "⌥S", menuKey: "s", keyCode: kVK_ANSI_S, carbon: optionKey, menuModifiers: [.option]),
        Shortcut(id: "opt-q", label: "⌥Q", menuKey: "q", keyCode: kVK_ANSI_Q, carbon: optionKey, menuModifiers: [.option]),
        Shortcut(id: "ctrl-opt-cmd-s", label: "⌃⌥⌘S", menuKey: "s", keyCode: kVK_ANSI_S, carbon: controlKey | optionKey | cmdKey, menuModifiers: [.control, .option, .command]),
    ]
}

/// Global hotkey through Carbon, which needs no Accessibility permission.
@MainActor final class HotKey {
    private static let savedKey = "shortcut"
    private static var action: () -> Void = {}
    private var ref: EventHotKeyRef?
    private(set) var shortcut: Shortcut

    init(action: @escaping () -> Void) {
        Self.action = action
        let saved = UserDefaults.standard.string(forKey: Self.savedKey)
        shortcut = Shortcut.all.first { $0.id == saved } ?? Shortcut.all[0]
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, _ in
            onRunLoop { MainActor.assumeIsolated { HotKey.action() } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// False when another app holds the shortcut.
    @discardableResult func register(_ new: Shortcut? = nil) -> Bool {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        if let new {
            shortcut = new
            UserDefaults.standard.set(new.id, forKey: Self.savedKey)
        }
        let id = EventHotKeyID(signature: 0x4153_5749, id: 1)
        return RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.carbon), id, GetEventDispatcherTarget(), 0, &ref) == noErr
    }
}
