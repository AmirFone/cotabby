import Carbon.HIToolbox
import Foundation

/// File overview:
/// One key combination that works in every app, registered with macOS itself.
///
/// Why not the event taps Cotabby already has: a tap is handed every key and has to answer for each
/// one, so another tap is another thing between the writer and their text. And this key is for the
/// moments when something is wrong, which may be that the taps are off. A hot key registered with
/// the system needs no permission, sees no other key, and the app in front never gets it.
///
/// Owned by whoever handles the key; unregisters when it goes.
@MainActor
final class GlobalHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let onPress: () -> Void

    /// Nil when macOS refuses the combination, which it does when another app holds it exclusively.
    init?(keyCode: Int, modifiers: Int, onPress: @escaping () -> Void) {
        self.onPress = onPress
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // The callback is a C function and cannot capture `self`, so `self` travels as the raw
        // pointer macOS hands back. Unretained is safe: the handler is removed in `deinit`.
        let callback: EventHandlerUPP = { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.onPress() }
            return noErr
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), callback, 1, &pressed, context, &handler) == noErr else { return nil }
        // "CTBY": says whose key it is in the event, as the API asks.
        let identifier = EventHotKeyID(signature: 0x4354_4259, id: 1)
        guard RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), identifier, GetApplicationEventTarget(), 0, &hotKey
        ) == noErr else {
            if let handler { RemoveEventHandler(handler) }
            handler = nil
            return nil
        }
    }

    isolated deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
