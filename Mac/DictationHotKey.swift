import Carbon
import Foundation

@MainActor
final class DictationHotKey {
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let onPress: @MainActor () -> Void

    init(onPress: @escaping @MainActor () -> Void) throws {
        self.onPress = onPress
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(), { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let key = Unmanaged<DictationHotKey>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { key.onPress() }
                return noErr
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler
        )
        guard status == noErr else { throw ShortcutUnavailable() }
        let identifier = EventHotKeyID(signature: 0x50444943, id: 1)
        let registered = RegisterEventHotKey(
            UInt32(kVK_Space), UInt32(controlKey | optionKey), identifier,
            GetApplicationEventTarget(), 0, &registration
        )
        if registered != noErr {
            if let handler { RemoveEventHandler(handler) }
            handler = nil
            throw ShortcutUnavailable()
        }
    }

    isolated deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }

    private struct ShortcutUnavailable: LocalizedError {
        var errorDescription: String? { "Could not register Control–Option–Space." }
    }
}
