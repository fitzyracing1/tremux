import XCTest
@testable import TremuxCore

final class LineEditorTests: XCTestCase {
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testTypingAndSubmit() {
        let e = LineEditor()
        XCTAssertEqual(e.feed(bytes("ls")), [.output("ls")])
        XCTAssertEqual(e.feed([0x0d]), [.output("\r\n"), .submit("ls")])
        XCTAssertEqual(e.line, "")
    }

    func testBackspace() {
        let e = LineEditor()
        _ = e.feed(bytes("lsx"))
        XCTAssertEqual(e.feed([0x7f]), [.output("\u{8} \u{8}")])
        XCTAssertEqual(e.line, "ls")
    }

    func testArrowsAndInsertInMiddle() {
        let e = LineEditor()
        e.prompt = "$ "
        _ = e.feed(bytes("ac"))
        _ = e.feed(bytes("\u{1b}[D"))
        XCTAssertEqual(e.cursor, 1)
        _ = e.feed(bytes("b"))
        XCTAssertEqual(e.line, "abc")
        _ = e.feed(bytes("\u{1b}[H"))
        XCTAssertEqual(e.cursor, 0)
        _ = e.feed(bytes("\u{1b}[F"))
        XCTAssertEqual(e.cursor, 3)
    }

    func testHistoryNavigation() {
        let e = LineEditor()
        e.historyProvider = { ["first", "second"] }
        _ = e.feed(bytes("draft"))
        _ = e.feed(bytes("\u{1b}[A"))
        XCTAssertEqual(e.line, "second")
        _ = e.feed(bytes("\u{1b}[A"))
        XCTAssertEqual(e.line, "first")
        _ = e.feed(bytes("\u{1b}[B"))
        _ = e.feed(bytes("\u{1b}[B"))
        XCTAssertEqual(e.line, "draft")
    }

    func testCtrlCAndCtrlL() {
        let e = LineEditor()
        _ = e.feed(bytes("junk"))
        XCTAssertEqual(e.feed([0x03]), [.output("^C\r\n"), .interrupt])
        XCTAssertEqual(e.line, "")
        XCTAssertEqual(e.feed([0x0c]), [.clearScreen])
    }

    func testCtrlUAndCtrlW() {
        let e = LineEditor()
        _ = e.feed(bytes("echo hello world"))
        _ = e.feed([0x17])
        XCTAssertEqual(e.line, "echo hello ")
        _ = e.feed([0x15])
        XCTAssertEqual(e.line, "")
    }

    func testUTF8AcrossChunks() {
        let e = LineEditor()
        let euro = Array("€".utf8)
        _ = e.feed([euro[0]])
        _ = e.feed(Array(euro[1...]))
        XCTAssertEqual(e.line, "€")
    }

    func testLoneEscapeIsIgnored() {
        let e = LineEditor()
        _ = e.feed([0x1b])
        _ = e.feed(bytes("x"))
        XCTAssertEqual(e.line, "x")
    }

    func testTabCompletion() {
        let e = LineEditor()
        e.completionProvider = { before in
            let word = String(before.split(separator: " ", omittingEmptySubsequences: false).last ?? "")
            return (word, ["mkdir"].filter { $0.hasPrefix(word) })
        }
        _ = e.feed(bytes("mk"))
        _ = e.feed([0x09])
        XCTAssertEqual(e.line, "mkdir ")
    }

    func testControlKeyMapping() {
        XCTAssertEqual(ControlKey.apply(to: Array("c".utf8)), [0x03])
        XCTAssertEqual(ControlKey.apply(to: Array("C".utf8)), [0x03])
        XCTAssertEqual(ControlKey.apply(to: Array("[".utf8)), [0x1b])
        XCTAssertEqual(ControlKey.apply(to: Array("1".utf8)), Array("1".utf8))
    }

    func testEndToEndWithShell() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tremux-e2e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let shell = Shell(home: home)
        let e = LineEditor()
        var outputs: [String] = []
        for event in e.feed(bytes("mkdir demo && cd demo && pwd\r")) {
            if case .submit(let line) = event { outputs.append(shell.execute(line).output) }
        }
        XCTAssertEqual(outputs, [shell.home.appendingPathComponent("demo").path + "\n"])
    }
}
