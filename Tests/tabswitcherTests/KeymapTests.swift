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
        XCTAssertEqual(act("cmd+n"), .next)
        XCTAssertEqual(act("n"), .next)
        XCTAssertEqual(act("cmd+tab"), .next)
        XCTAssertEqual(act("cmd+shift+tab"), .prev)
        XCTAssertEqual(act("cmd+k"), .prev)
        XCTAssertEqual(act("cmd+p"), .prev)
        XCTAssertEqual(act("p"), .prev)
        XCTAssertEqual(act("cmd+i"), .pin)
        XCTAssertEqual(act("cmd+shift+p"), .preview)
        XCTAssertEqual(act("shift+p"), .preview)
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
        XCTAssertEqual(act("cmd+n", search: true), .next)
        XCTAssertEqual(act("ctrl+n", search: true), .next)
        XCTAssertEqual(act("cmd+p", search: true), .prev)
        XCTAssertEqual(act("ctrl+k", search: true), .prev)
        XCTAssertEqual(act("cmd+shift+p", search: true), .preview)
        XCTAssertNil(act("shift+p", search: true))
        XCTAssertNil(act("p", search: true))
        XCTAssertNil(act("cmd+v", search: true))
        XCTAssertEqual(act("tab", search: true), .next)
        XCTAssertEqual(act("shift+tab", search: true), .prev)
        XCTAssertEqual(act("down", search: true), .next)
        XCTAssertEqual(act("return", search: true), .switchTo)
        XCTAssertNil(act("cmd+x", search: true))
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

final class ClaudeModeTests: XCTestCase {
    func testHoldingAltUsesSameBindings() {
        let km = Keymap()
        func act(_ s: String) -> KeyAction? {
            let k = KeySpec(s)!
            return km.action(code: k.code, mods: k.mods, search: false, hold: .alt)
        }
        XCTAssertEqual(act("alt+tab"), .next)
        XCTAssertEqual(act("alt+shift+tab"), .prev)
        XCTAssertEqual(act("alt+j"), .next)
        XCTAssertEqual(act("alt+q"), .quitApp)
        XCTAssertEqual(act("alt+m"), .minimizeWindow)
        XCTAssertEqual(act("j"), .next)   // pinned
    }

    func testClaudeActivateConfig() throws {
        XCTAssertEqual(Keymap().claudeActivate, KeySpec("alt+tab"))
        XCTAssertEqual(try parseConfig("keys:\n  claude_activate: ctrl+tab").keys.claudeActivate, KeySpec("ctrl+tab"))
        XCTAssertNil(try parseConfig("keys:\n  claude_activate: []").keys.claudeActivate)
        XCTAssertEqual(try parseConfig("claude_kitty_sockets: /tmp/k*").claudeKittySockets, ["/tmp/k*"])
    }

    func testIcons() throws {
        XCTAssertEqual(try parseConfig("icons:\n  org.mozilla.firefox: ~/x.png").icons, ["org.mozilla.firefox": "~/x.png"])
        XCTAssertEqual(try parseConfig("max_rows: 5").icons, [:])
    }

    func testTitles() {
        XCTAssertTrue(ClaudeScanner.isClaude(command: "2.1.336", title: ""))
        XCTAssertTrue(ClaudeScanner.isClaude(command: "claude", title: ""))
        XCTAssertFalse(ClaudeScanner.isClaude(command: "zsh", title: "✳ x"))
        XCTAssertFalse(ClaudeScanner.isClaude(command: "1.2", title: ""))
        XCTAssertTrue(ClaudeScanner.isAgy(command: "antigravity"))
        XCTAssertTrue(ClaudeScanner.isAgy(command: "agy"))
        XCTAssertFalse(ClaudeScanner.isAgy(command: "zsh"))
        XCTAssertEqual(SessionFiles.profileTag(configDirName: ".claude-work"), "cwk")
        XCTAssertEqual(SessionFiles.profileTag(configDirName: ".claude-personal"), "cpr")
        XCTAssertEqual(SessionFiles.profileTag(configDirName: ".claude"), "")
        XCTAssertEqual(AgySessionFiles.parseWorkspacePath(#"["file:///Users/me/repos/tabswitcher"]"#),
                       "/Users/me/repos/tabswitcher")
        XCTAssertEqual(AgySessionFiles.parseWorkspacePath("[]"), "")
        XCTAssertTrue(ClaudeScanner.cleanTitle("✳ Fix sidebar") == ("Fix sidebar", false))
        XCTAssertTrue(ClaudeScanner.cleanTitle("⠐ Fix sidebar") == ("Fix sidebar", true))
        XCTAssertTrue(ClaudeScanner.cleanTitle("plain") == ("plain", false))
        XCTAssertTrue(ClaudeScanner.cleanTitle("✳") == ("Claude", false))
    }

    func testKittyCustomVarsProtocol() {
        let base = ClaudeScanner.WindowDesc(title: "zsh", cwd: "/tmp/app", busy: false, claude: false)
        let applied = ClaudeScanner.applyCustomVars(base, userVars: [
            "tabswitcher_title": "Prod Cluster",
            "tabswitcher_subtitle": "k8s · prod",
            "tabswitcher_icon": "sf:server.rack:#326CE5",
            "tabswitcher_badge": "k8s:#326CE5",
        ])
        XCTAssertEqual(applied.title, "Prod Cluster")
        XCTAssertEqual(applied.customSubtitle, "k8s · prod")
        XCTAssertEqual(applied.customIcon, "sf:server.rack:#326CE5")
        XCTAssertEqual(applied.tag, "k8s")
        XCTAssertEqual(applied.badgeColor, "#326CE5")

        let plain = BadgeIcon.parseBadgeSpec("db")
        XCTAssertEqual(plain.text, "db")
        XCTAssertNil(plain.color)
        let nonHex = BadgeIcon.parseBadgeSpec("a:b")
        XCTAssertEqual(nonHex.text, "a:b")
        XCTAssertNil(nonHex.color)

        let sbar1 = BadgeIcon.splitIconSpec("whats_app:#25D366")
        XCTAssertEqual(sbar1.0, "whats_app")
        XCTAssertNotNil(sbar1.1)
        let sbar2 = BadgeIcon.splitIconSpec(":whats_app::#25D366")
        XCTAssertEqual(sbar2.0, ":whats_app:")
        XCTAssertNotNil(sbar2.1)
    }
}

final class SessionFilesTests: XCTestCase {
    func testPaneTitle() {
        XCTAssertEqual(ClaudeScanner.paneTitle(title: "", command: "nvim"), "nvim")
        XCTAssertEqual(ClaudeScanner.paneTitle(title: "mac.local", command: "zsh"), "zsh")
        XCTAssertEqual(ClaudeScanner.paneTitle(title: "build logs", command: "zsh"), "build logs")
        XCTAssertEqual(ClaudeScanner.folderName(NSHomeDirectory()), "~")
        XCTAssertEqual(ClaudeScanner.folderName("/a/b/mailsync"), "mailsync")
    }

    func testProjectDirName() {
        XCTAssertEqual(SessionFiles.projectDirName("/Users/dr_selump14/repos/my-project/mailsync"),
                       "-Users-dr-selump14-repos-my-project-mailsync")
    }

    func testCleanPrompt() {
        XCTAssertEqual(SessionFiles.cleanPrompt("on tabswitcher add confirmation when quit app"),
                       "on tabswitcher add confirmation when quit app")
        XCTAssertNil(SessionFiles.cleanPrompt("gc"))
        XCTAssertNil(SessionFiles.cleanPrompt("nice .. gc"))
        XCTAssertNil(SessionFiles.cleanPrompt("i see.. thanks"))
        XCTAssertEqual(SessionFiles.cleanPrompt("fix sidebar default"), "fix sidebar default")
        XCTAssertNil(SessionFiles.cleanPrompt("/rename foo bar baz"))
        XCTAssertEqual(SessionFiles.cleanPrompt("<pasted_content id=\"1\">secret\nstuff</pasted_content> fix the auth bug please\nmore"),
                       "fix the auth bug please")
        XCTAssertNil(SessionFiles.cleanPrompt("<command-name>/rename</command-name><command-args>x</command-args>"))
    }

    func testHumanPrompt() {
        let human = #"{"type":"user","isSidechain":false,"message":{"role":"user","content":"make the sidebar hidden by default"},"origin":{"kind":"human"}}"#
        XCTAssertEqual(SessionFiles.humanPrompt(human), "make the sidebar hidden by default")
        let tool = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#
        XCTAssertNil(SessionFiles.humanPrompt(tool))
        let side = #"{"type":"user","isSidechain":true,"message":{"role":"user","content":"agent prompt goes here"}}"#
        XCTAssertNil(SessionFiles.humanPrompt(side))
    }

    func testSpotifyNowPlaying() {
        let list = "│▶   2      Other Song • Live        Someone      3:34   │\n"
        func screen(_ line: String) -> String {
            list + "┌Playback──────┐\n│\u{10EEEE}\u{10EEEE} \(line)      │\n│ Album │\n└──────┘\n"
        }
        XCTAssertEqual(ClaudeScanner.nowPlaying(screen: screen("▶ Secret of my heart • Mai Kuraki")),
                       "▶ Secret of my heart • Mai Kuraki")
        XCTAssertEqual(ClaudeScanner.nowPlaying(screen: screen("▌▌ Song • A, B")), "▌▌ Song • A, B")
        XCTAssertNil(ClaudeScanner.nowPlaying(screen: list))
        XCTAssertNil(ClaudeScanner.nowPlaying(screen: screen("No playback found")))
        XCTAssertTrue(ClaudeScanner.isSpotifyPlayer(command: ".spotify_player"))
        XCTAssertFalse(ClaudeScanner.isSpotifyPlayer(command: "zsh"))
    }
}
