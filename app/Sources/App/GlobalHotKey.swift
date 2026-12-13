import Carbon.HIToolbox
import Foundation
import VoiceAssistantLibrary

/// A system-wide hotkey that reports press and release. Uses Carbon's
/// `RegisterEventHotKey`, which needs no Accessibility permission.
final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let onPress: () -> Void
    private let onRelease: () -> Void

    /// Cmd+Shift+V by default.
    init(keyCode: UInt32 = UInt32(kVK_ANSI_V), modifiers: UInt32 = UInt32(cmdKey | shiftKey),
         onPress: @escaping () -> Void, onRelease: @escaping () -> Void) {
        self.onPress = onPress
        self.onRelease = onRelease
        shortcut = HotKeyShortcut(keyCode: keyCode, modifiers: modifiers)

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            let kind = GetEventKind(event)
            DispatchQueue.main.async {
                if kind == UInt32(kEventHotKeyPressed) {
                    hotKey.onPress()
                } else if kind == UInt32(kEventHotKeyReleased) {
                    hotKey.onRelease()
                }
            }
            return noErr
        }, eventTypes.count, &eventTypes, context, &handlerRef)

        _ = register(shortcut)
    }

    private var shortcut: HotKeyShortcut

    /// Registers a new shortcut in place of the current one. If it cannot be
    /// registered (another app has it), the current one is kept and this
    /// returns false.
    func change(to newShortcut: HotKeyShortcut) -> Bool {
        unregister()
        if register(newShortcut) {
            shortcut = newShortcut
            return true
        }
        _ = register(shortcut)
        return false
    }

    /// Stops listening for the hotkey (while Settings records a new one).
    func suspend() { unregister() }

    func resume() {
        if hotKeyRef == nil { _ = register(shortcut) }
    }

    private func register(_ shortcut: HotKeyShortcut) -> Bool {
        let id = EventHotKeyID(signature: OSType(0x424C_4741), id: 1) // "BLGA"
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        hotKeyRef = ref
        return true
    }

    private func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
