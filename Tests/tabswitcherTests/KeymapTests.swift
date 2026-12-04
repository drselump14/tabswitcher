import XCTest
@testable import tabswitcher

final class KeymapTests: XCTestCase {
    let km = Keymap()
    func k(_ s: String) -> KeySpec { KeySpec(s)! }
    func act(_ s: String, search: Bool = false) -> KeyAction? {
        let spec = k(s)
        return km.action(code: spec.code, mods: spec.mods, search: search)
    }

    func testListModeIgnoresHoldModifier() {
        XCTAssertEqual(act("cmd+j"), .next)
        XCTAssertEqual(act("j"), .next)          // pinned, cmd released
        XCTAssertNil(act("cmd+n"))
        XCTAssertEqual(act("cmd+tab"), .next)
        XCTAssertEqual(act("cmd+shift+tab"), .prev)
        XCTAssertEqual(act("cmd+k"), .prev)
        XCTAssertEqual(act("cmd+i"), .pin)
        XCTAssertEqual(act("cmd+p"), .preview)
        XCTAssertEqual(act("p"), .preview)
        XCTAssertEqual(act("cmd+,"), .openConfig)
        XCTAssertEqual(act("cmd+m"), .minimizeWindow)
        XCTAssertEqual(act("m"), .minimizeWindow)   // pinned
        XCTAssertEqual(act("cmd+q"), .quitApp)
        XCTAssertEqual(act("escape"), .cancel)
        XCTAssertEqual(act("cmd+return"), .switchTo)
        XCTAssertNil(act("cmd+x"))
    }

    func testSearchModeKeepsTyping() {
        XCTAssertNil(act("n", search: true))       // typed into the query
        XCTAssertNil(act("s", search: true))
        XCTAssertEqual(act("cmd+j", search: true), .next)
        XCTAssertEqual(act("ctrl+n", search: true), .next)
        XCTAssertEqual(act("ctrl+k", search: true), .prev)
        XCTAssertEqual(act("cmd+p", search: true), .preview)
        XCTAssertNil(act("p", search: true))
        XCTAssertEqual(act("tab", search: true), .next)
        XCTAssertEqual(act("shift+tab", search: true), .prev)
        XCTAssertEqual(act("down", search: true), .next)
        XCTAssertEqual(act("return", search: true), .switchTo)
        XCTAssertNil(act("cmd+v", search: true))
        XCTAssertNil(act("m", search: true))           // typed into the query
        XCTAssertEqual(act("cmd+m", search: true), .minimizeWindow)
    }

    func testParseOverrides() throws {
        let cfg = try parseConfig("""
        keys:
          activate: alt+tab
          next: [alt+tab, l]
          pin: []
          bogus: x
        """)
        XCTAssertEqual(cfg.keys.activate, k("alt+tab"))
        XCTAssertEqual(cfg.keys.holdMods, .alt)
        XCTAssertEqual(cfg.keys.action(code: k("l").code, mods: .alt, search: false), .next)
        XCTAssertNil(cfg.keys.action(code: k("i").code, mods: .alt, search: false))   // pin disabled
        XCTAssertEqual(cfg.keys.bindings[.prev], Keymap.defaultBindings[.prev])     // untouched default
    }

    func testBadSpecs() {
        XCTAssertNil(KeySpec("cmd+nope"))
        XCTAssertNil(KeySpec("hyper+a"))
        XCTAssertEqual(KeySpec("Cmd+Shift+Tab"), KeySpec(code: 48, mods: [.cmd, .shift]))
    }
}
