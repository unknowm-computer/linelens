import AppKit
import Carbon

enum ShortcutAction: UInt32, CaseIterable, Identifiable {
    case capture = 1, stop, peek

    var id: Self { self }
    var title: String {
        switch self {
        case .capture: "영역 선택"
        case .stop: "인식 해제"
        case .peek: "원문 보기 전환"
        }
    }
    var setting: WritableKeyPath<AppSettings, KeyboardShortcut?> {
        switch self {
        case .capture: \.captureShortcut
        case .stop: \.stopShortcut
        case .peek: \.peekShortcut
        }
    }

    static let conflictMessage = "다른 기능에 지정된 단축키입니다. 다른 조합을 선택해 주세요."
}

@MainActor
final class GlobalHotKeyService {
    typealias Register = @MainActor (KeyboardShortcut, ShortcutAction) -> EventHotKeyRef?
    typealias Unregister = @MainActor (EventHotKeyRef) -> OSStatus

    private let register: Register
    private let unregister: Unregister
    private var handler: EventHandlerRef?
    private var registrations: [ShortcutAction: (shortcut: KeyboardShortcut, reference: EventHotKeyRef)] = [:]
    var onCapture: (() -> Void)?
    var onStop: (() -> Void)?
    var onPeek: (() -> Void)?
    private var peekKeyIsDown = false

    convenience init() {
        self.init(register: { shortcut, action in
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                             EventHotKeyID(signature: 0x4C4C4E53, id: action.rawValue),
                                             GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference)
            return status == noErr ? reference : nil
        }, unregister: { UnregisterEventHotKey($0) })
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                          EventParamType(typeEventHotKeyID), nil,
                                          MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr else { return status }
            guard identifier.signature == 0x4C4C4E53,
                  let action = ShortcutAction(rawValue: identifier.id) else { return OSStatus(eventNotHandledErr) }
            let service = Unmanaged<GlobalHotKeyService>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Carbon delivers application hot-key events on the application's main event loop.
            MainActor.assumeIsolated {
                service.handleHotKey(action, pressed: pressed)
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    init(register: @escaping Register, unregister: @escaping Unregister) {
        self.register = register
        self.unregister = unregister
    }

    func handleHotKey(_ action: ShortcutAction, pressed: Bool) {
        switch action {
        case .capture: if pressed { onCapture?() }
        case .stop: if pressed { onStop?() }
        case .peek:
            guard peekKeyIsDown != pressed else { return }
            peekKeyIsDown = pressed
            if pressed { onPeek?() }
        }
    }

    func setShortcut(_ shortcut: KeyboardShortcut?, for action: ShortcutAction) -> String? {
        let previous = registrations[action]
        var replacement: EventHotKeyRef?
        if let shortcut {
            if previous?.shortcut.hasSameCombination(as: shortcut) == true { return nil }
            if registrations.contains(where: { $0.key != action && $0.value.shortcut.hasSameCombination(as: shortcut) }) {
                return ShortcutAction.conflictMessage
            }
            guard let reference = register(shortcut, action) else {
                return "\(shortcut.label) 단축키를 등록하지 못했습니다. 다른 키 조합을 지정해 주세요."
            }
            replacement = reference
        }

        // Keep the working combination reserved until the replacement is registered.
        if let previous, unregister(previous.reference) != noErr {
            if let replacement { _ = unregister(replacement) }
            return "기존 단축키를 해제하지 못했습니다. 다시 시도해 주세요."
        }
        if let shortcut, let replacement {
            registrations[action] = (shortcut, replacement)
        } else {
            registrations[action] = nil
        }
        if action == .peek { peekKeyIsDown = false }
        return nil
    }

    func shutdown() {
        peekKeyIsDown = false
        for registration in registrations.values { _ = unregister(registration.reference) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
