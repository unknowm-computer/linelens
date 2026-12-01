import Carbon
import XCTest
@testable import LineLens

@MainActor
final class GlobalHotKeyTests: XCTestCase {
    @MainActor
    private final class Registry {
        var active: [EventHotKeyRef: KeyboardShortcut] = [:]
        var blocked: KeyboardShortcut?
        var operations: [String] = []
        private var nextID = 1

        func service() -> GlobalHotKeyService {
            GlobalHotKeyService(register: { shortcut, _ in
                self.operations.append("register " + shortcut.key)
                guard self.blocked?.hasSameCombination(as: shortcut) != true else { return nil }
                let reference = EventHotKeyRef(bitPattern: self.nextID)!
                self.nextID += 1
                self.active[reference] = shortcut
                return reference
            }, unregister: { reference in
                guard let shortcut = self.active.removeValue(forKey: reference) else { return OSStatus(paramErr) }
                self.operations.append("unregister " + shortcut.key)
                return noErr
            })
        }
    }

    private let first = KeyboardShortcut(keyCode: 10, modifiers: UInt32(cmdKey), key: "A")
    private let second = KeyboardShortcut(keyCode: 11, modifiers: UInt32(cmdKey), key: "B")
    private let third = KeyboardShortcut(keyCode: 12, modifiers: UInt32(cmdKey), key: "C")

    func testPeekFiresOncePerPressAndDoesNotFireOnRelease() {
        let service = Registry().service()
        var toggles = 0
        service.onPeek = { toggles += 1 }
        service.handleHotKey(.peek, pressed: true)
        service.handleHotKey(.peek, pressed: true)
        service.handleHotKey(.peek, pressed: false)
        XCTAssertEqual(toggles, 1)
        service.handleHotKey(.peek, pressed: true)
        XCTAssertEqual(toggles, 2)
    }

    func testPeekConflictsPreserveAllThreeBindings() {
        let original = UserDefaults.standard.data(forKey: "settings")
        defer { UserDefaults.standard.set(original, forKey: "settings") }
        let registry = Registry()
        let model = AppModel(hotKeys: registry.service())
        var settings = AppSettings()
        settings.captureShortcut = first
        settings.stopShortcut = second
        settings.peekShortcut = third
        model.settings = settings
        model.registerSavedShortcuts()
        let active = registry.active
        XCTAssertEqual(active.count, 3)
        XCTAssertEqual(model.setShortcut(first, for: .peek), ShortcutAction.conflictMessage)
        XCTAssertEqual(model.setShortcut(second, for: .peek), ShortcutAction.conflictMessage)
        XCTAssertEqual(model.setShortcut(third, for: .stop), ShortcutAction.conflictMessage)
        XCTAssertEqual(registry.active, active)
        XCTAssertEqual(AppSettings.load(), settings)
        XCTAssertNil(model.setShortcut(nil, for: .peek))
        XCTAssertEqual(registry.active.count, 2)
        model.shutdown()
    }

    func testFailedEditPreservesBothRegistrationsAndSavedSettings() {
        let original = UserDefaults.standard.data(forKey: "settings")
        defer { UserDefaults.standard.set(original, forKey: "settings") }
        let registry = Registry()
        let model = AppModel(hotKeys: registry.service())
        model.settings.captureShortcut = first
        model.settings.stopShortcut = second
        model.registerSavedShortcuts()
        let active = registry.active
        let saved = AppSettings.load()
        registry.operations = []
        registry.blocked = third
        XCTAssertNotNil(model.setShortcut(third, for: .capture))
        XCTAssertEqual(registry.operations, ["register C"])
        XCTAssertEqual(registry.active, active)
        XCTAssertEqual(model.settings, saved)
        XCTAssertEqual(AppSettings.load(), saved)

        var differentlyLabelled = second
        differentlyLabelled.key = "ㅂ"
        XCTAssertEqual(model.setShortcut(differentlyLabelled, for: .capture), ShortcutAction.conflictMessage)
        XCTAssertNil(model.setShortcut(differentlyLabelled, for: .stop))
        XCTAssertEqual(registry.operations, ["register C"])
        XCTAssertEqual(AppSettings.load().stopShortcut, differentlyLabelled)

        registry.blocked = nil
        XCTAssertNil(model.setShortcut(third, for: .capture))
        XCTAssertEqual(registry.operations.suffix(2), ["register C", "unregister A"])
        XCTAssertEqual(AppSettings.load().captureShortcut, third)
        XCTAssertNil(model.setShortcut(nil, for: .stop))
        XCTAssertNil(AppSettings.load().stopShortcut)
        XCTAssertEqual(Array(registry.active.values), [third])
        model.shutdown()
        XCTAssertTrue(registry.active.isEmpty)
    }

    func testStartupKeepsAvailableBindingWhenAnotherIsUnavailable() {
        let original = UserDefaults.standard.data(forKey: "settings")
        defer { UserDefaults.standard.set(original, forKey: "settings") }
        let registry = Registry()
        let model = AppModel(hotKeys: registry.service())
        model.settings.captureShortcut = first
        model.settings.stopShortcut = second
        registry.blocked = first
        model.registerSavedShortcuts()
        XCTAssertNotNil(model.hotKeyError)
        XCTAssertEqual(Array(registry.active.values), [second])
        XCTAssertEqual(AppSettings.load().captureShortcut, first)
        XCTAssertNil(model.setShortcut(third, for: .capture))
        XCTAssertNil(model.hotKeyError)
        XCTAssertEqual(registry.active.count, 2)
        model.shutdown()
    }

    func testRepairingLegacyDuplicateReactivatesOtherSavedBinding() {
        let original = UserDefaults.standard.data(forKey: "settings")
        defer { UserDefaults.standard.set(original, forKey: "settings") }
        let registry = Registry()
        let model = AppModel(hotKeys: registry.service())
        model.settings.captureShortcut = first
        model.settings.stopShortcut = first
        model.registerSavedShortcuts()
        XCTAssertEqual(model.hotKeyError, ShortcutAction.conflictMessage)
        XCTAssertEqual(registry.active.count, 1)
        XCTAssertNil(model.setShortcut(second, for: .capture))
        XCTAssertNil(model.hotKeyError)
        XCTAssertEqual(registry.active.count, 2)
        XCTAssertEqual(AppSettings.load().stopShortcut, first)
        model.shutdown()
    }
}
