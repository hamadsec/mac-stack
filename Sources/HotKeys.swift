// Global keyboard shortcuts via Carbon RegisterEventHotKey.
// This only receives the exact shortcuts registered below; it cannot see other keystrokes,
// so no Input Monitoring permission is needed.
import Carbon

@MainActor
enum HotKeys {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false
    private static var nextID: UInt32 = 1

    nonisolated static let ctrlOpt = UInt32(controlKey | optionKey)

    static func register(_ keyCode: Int, _ mods: UInt32 = ctrlOpt, _ action: @escaping () -> Void) {
        installIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4D53_544B), id: id) // 'MSTK'
        if RegisterEventHotKey(UInt32(keyCode), mods, hkID, GetEventDispatcherTarget(), 0, &ref) == noErr,
           let ref {
            refs.append(ref)
            handlers[id] = action
        } else {
            NSLog("mac-stack: could not register hotkey code \(keyCode) (already taken?)")
        }
    }

    private static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            MainActor.assumeIsolated { HotKeys.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
