import XCTest
import AppKit
import Carbon.HIToolbox
@testable import VoiceAssistantLibrary

final class HotKeyTests: XCTestCase {
    func testDisplayString() {
        XCTAssertEqual(HotKeyShortcut.standard.displayString, "⇧⌘V")
        let all = HotKeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey))
        XCTAssertEqual(all.displayString, "⌃⌥⇧⌘Space")
        XCTAssertEqual(HotKeyShortcut(keyCode: UInt32(kVK_F5), modifiers: UInt32(optionKey)).displayString, "⌥F5")
        XCTAssertEqual(HotKeyShortcut.keyName(999), "Key 999")
    }

    func testModifierEncoding() {
        XCTAssertEqual(HotKeyShortcut.carbonModifiers(from: [.command, .shift]), UInt32(cmdKey | shiftKey))
        XCTAssertEqual(HotKeyShortcut.carbonModifiers(from: [.option, .control]), UInt32(optionKey | controlKey))
        XCTAssertEqual(HotKeyShortcut.carbonModifiers(from: [.capsLock]), 0)
    }

    func testNeedsCommandOptionOrControl() {
        XCTAssertTrue(HotKeyShortcut.standard.isValid)
        XCTAssertFalse(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(shiftKey)).isValid)
        XCTAssertFalse(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: 0).isValid)
    }

    func testSetHotkeyPersistsAndRejects() {
        let defaults = makeTestDefaults()
        let model = VoiceAssistantModel.forTesting(defaults: defaults)
        let optionSpace = HotKeyShortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        XCTAssertTrue(model.setHotkey(optionSpace))
        XCTAssertEqual(VoiceAssistantModel.forTesting(defaults: defaults).hotkey, optionSpace)

        XCTAssertFalse(model.setHotkey(HotKeyShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: 0)))
        XCTAssertEqual(model.hotkeyError, "Use ⌘, ⌥ or ⌃ with a key.")
        XCTAssertEqual(model.hotkey, optionSpace)

        model.hotkeyRegistrar = { _ in false }
        XCTAssertFalse(model.setHotkey(.standard))
        XCTAssertEqual(model.hotkeyError, "⇧⌘V is already in use. Try another.")
        XCTAssertEqual(model.hotkey, optionSpace)

        model.hotkeyRegistrar = { _ in true }
        model.resetHotkey()
        XCTAssertEqual(model.hotkey, .standard)
        XCTAssertNil(model.hotkeyError)
    }
}
