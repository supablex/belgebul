import AppKit
import Carbon.HIToolbox

/// A global Carbon hot key.  It does not use an accessibility permission or an
/// NSEvent global monitor, so it continues to work while another app is active.
@MainActor
final class GlobalHotKey {
    enum RegistrationError: LocalizedError {
        case eventHandler(OSStatus)
        case registration(OSStatus)
        case alreadyRegistered

        var errorDescription: String? {
            switch self {
            case .alreadyRegistered:
                return "Bu kısayol zaten bu uygulamada kayıtlı."
            case let .eventHandler(status):
                return "Global kısayol olay işleyicisi kurulamadı (OSStatus: \(status))."
            case let .registration(status) where status == OSStatus(eventHotKeyExistsErr):
                return "Option+S başka bir uygulama veya açık BelgeBul kopyası tarafından kullanılıyor. Çakışan kısayolu kapatıp BelgeBul’u yeniden açın."
            case let .registration(status):
                return "Option+S kaydedilemedi (OSStatus: \(status)). Sistem kısayol ayarlarında bu kombinasyonun başka bir uygulama tarafından engellenmediğini kontrol edin."
            }
        }
    }

    /// The virtual-key code for the US/ANSI S key.  Carbon hot keys use the
    /// physical key code, so the shortcut stays on the same key in every layout.
    nonisolated static let sKeyCode: UInt32 = 1
    nonisolated static let optionModifiers: UInt32 = UInt32(optionKey)

    private nonisolated static let signature: OSType = 0x426C6742 // "BlgB"
    private nonisolated static let identifier: UInt32 = 1

    private let keyCode: UInt32
    private let modifiers: UInt32
    private var eventHotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var onPress: (@MainActor () -> Void)?

    init(keyCode: UInt32 = GlobalHotKey.sKeyCode,
         modifiers: UInt32 = GlobalHotKey.optionModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(keyCode: UInt32 = GlobalHotKey.sKeyCode,
         modifiers: UInt32 = GlobalHotKey.optionModifiers,
         onPress: @escaping @MainActor () -> Void) throws {
        self.keyCode = keyCode
        self.modifiers = modifiers
        try register(onPress: onPress)
    }

    func register(onPress: @escaping @MainActor () -> Void) throws {
        guard eventHotKey == nil, eventHandler == nil else {
            throw RegistrationError.alreadyRegistered
        }

        self.onPress = onPress
        var eventType = EventTypeSpec(
            eventClass: UInt32(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { next, event, userData in GlobalHotKey.eventHandlerCallback(next, event, userData) },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        guard handlerStatus == noErr else {
            self.onPress = nil
            eventHandler = nil
            throw RegistrationError.eventHandler(handlerStatus)
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.identifier)
        let registrationStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &eventHotKey
        )
        guard registrationStatus == noErr else {
            if let eventHandler {
                RemoveEventHandler(eventHandler)
                self.eventHandler = nil
            }
            self.onPress = nil
            eventHotKey = nil
            throw RegistrationError.registration(registrationStatus)
        }
    }

    func unregister() {
        if let eventHotKey {
            UnregisterEventHotKey(eventHotKey)
            self.eventHotKey = nil
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
        onPress = nil
    }

    private func invoke() {
        onPress?()
    }

    private nonisolated static func eventHandlerCallback(
        _ nextHandler: EventHandlerCallRef?,
        _ event: EventRef?,
        _ userData: UnsafeMutableRawPointer?
    ) -> OSStatus {
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }

        var receivedID = EventHotKeyID(signature: 0, id: 0)
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &receivedID
        )
        guard status == noErr,
              receivedID.signature == Self.signature,
              receivedID.id == Self.identifier else { return OSStatus(eventNotHandledErr) }

        // Carbon delivers application-target hot-key events on the main event
        // thread.  Keep that fast path synchronous, while retaining a safe
        // fallback for an unusual non-main delivery context.  The weak capture
        // prevents a queued callback from extending the hot-key owner's life.
        let instance = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
        if Thread.isMainThread {
            MainActor.assumeIsolated { instance.invoke() }
        } else {
            Task { @MainActor [weak instance] in instance?.invoke() }
        }
        return noErr
    }

    isolated deinit { unregister() }
}
