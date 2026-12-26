import AppKit
import Carbon.HIToolbox

/// Global shortcuts for the app in front: ⌃⌥⌘↑ louder, ⌃⌥⌘↓ quieter, ⌃⌥⌘M mute.
/// ⌃⌥ alone belongs to VoiceOver and to several window managers.
///
/// Registered hot keys need no permission. Catching the volume keys would need Accessibility access, which lets an
/// app read and control everything on screen.
@MainActor
final class Shortcuts {
    enum Action: UInt32, CaseIterable {
        case louder = 1, quieter, mute
        var key: Int { switch self { case .louder: kVK_UpArrow; case .quieter: kVK_DownArrow; case .mute: kVK_ANSI_M } }
    }

    private let perform: (Action) -> Void
    private var hotKeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var repeating: Timer?
    private var held: Action?

    init(perform: @escaping (Action) -> Void) { self.perform = perform }

    /// Returns false if macOS refuses. It does not say when another app uses the same keys: then both get them.
    func enable() -> Bool {
        guard hotKeys.isEmpty else { return true }
        if handler == nil {
            var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                          EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &id)
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed), number = id.id
                // Carbon delivers these on the main thread.
                MainActor.assumeIsolated {
                    let shortcuts = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                    if let action = Action(rawValue: number) { shortcuts.handle(action, pressed: pressed) }
                }
                return noErr
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        for action in Action.allCases {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x46414452), id: action.rawValue) // 'FADR'
            let status = RegisterEventHotKey(UInt32(action.key), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &ref)
            guard status == noErr, let ref else { disable(); return false }
            hotKeys.append(ref)
        }
        return true
    }

    func disable() {
        letGo()
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys = []
    }

    private func letGo() {
        repeating?.invalidate()
        repeating = nil
        held = nil
    }

    private func handle(_ action: Action, pressed: Bool) {
        guard pressed else {
            if action == held { letGo() } // not when an earlier key comes up after the next went down
            return
        }
        letGo()
        perform(action)
        guard action != .mute else { return }
        held = action
        // Hot keys do not repeat by themselves when held.
        repeating = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeating = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { _ in
                    MainActor.assumeIsolated { self?.repeatHeld() }
                }
            }
        }
    }

    private func repeatHeld() {
        // The key-up can get lost, for example when the screen locks.
        guard let held, modifiersDown() else { return letGo() }
        perform(held)
    }

    /// Replaced by the test, which has no real keys to hold.
    var modifiersDown: () -> Bool = { NSEvent.modifierFlags.isSuperset(of: [.control, .option, .command]) }
}
