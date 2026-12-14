import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class HotKeyEngine {
    private static let signature: OSType = 0x5141_534B  // "QASK"
    private static let hotKeyID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var currentSpec: HotKeySpec = .defaultSpec
    private var isSuspended = false

    var onTriggered: (() -> Void)?

    init() {
        installCarbonHandler()
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    @discardableResult
    func register(_ spec: HotKeySpec) -> Bool {
        currentSpec = spec.sanitized()
        unregisterCurrentHotKey()
        guard !isSuspended else {
            return true
        }
        return registerCurrentHotKey()
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else {
            return
        }
        isSuspended = suspended
        if suspended {
            unregisterCurrentHotKey()
        } else {
            _ = registerCurrentHotKey()
        }
    }

    private func installCarbonHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                hotKeyID.signature == HotKeyEngine.signature,
                hotKeyID.id == HotKeyEngine.hotKeyID
            else {
                return OSStatus(eventNotHandledErr)
            }

            let engine = Unmanaged<HotKeyEngine>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                engine.onTriggered?()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPointer,
            &eventHandlerRef
        )
    }

    private func registerCurrentHotKey() -> Bool {
        guard let keyCode = currentSpec.keyCode else {
            return false
        }
        let modifiers = currentSpec.carbonModifiers
        guard modifiers != 0 else {
            return false
        }
        let eventID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            eventID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let registeredRef = ref else {
            return false
        }
        hotKeyRef = registeredRef
        return true
    }

    private func unregisterCurrentHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }
}
