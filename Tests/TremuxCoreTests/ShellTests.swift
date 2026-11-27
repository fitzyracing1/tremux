import Foundation
import XCTest
@testable import TremuxCore

final class ShellTests: ShellTestCase {
    func testPipes() {
        write("f", "piped text\n")
        XCTAssertEqual(run("cat f | cat | cat"), "piped text\n")
        XCTAssertEqual(run("echo hi | cat"), "hi\n")
    }

    func testRedirects() {
        run("echo one > out.txt")
        XCTAssertEqual(contents("out.txt"), "one\n")
        run("echo two >> out.txt")
        XCTAssertEqual(contents("out.txt"), "one\ntwo\n")
        run("echo three > out.txt")
        XCTAssertEqual(contents("out.txt"), "three\n")
        XCTAssertEqual(run("cat < out.txt"), "three\n")
        XCTAssertTrue(run("cat < missing").contains("No such file"))
    }

    func testRedirectedLsHasNoColors() {
        run("mkdir d")
        run("ls > list")
        XCTAssertEqual(contents("list")?.contains("\u{1b}"), false)
    }

    func testSequencesAndConditionals() {
        XCTAssertEqual(run("echo a; echo b"), "a\nb\n")
        XCTAssertEqual(run("cd nope && echo yes").contains("yes"), false)
        XCTAssertTrue(run("cd nope || echo fallback").contains("fallback"))
        XCTAssertEqual(run("true_cmd_missing; echo $?"), "tremux: true_cmd_missing: command not found\n127\n")
    }

    func testGlob() {
        write("a.txt", ""); write("b.txt", ""); write("c.md", "")
        XCTAssertEqual(run("echo *.txt"), "a.txt b.txt\n")
        XCTAssertEqual(run("echo '*.txt'"), "*.txt\n")
        XCTAssertEqual(run("echo *.none"), "*.none\n")
        run("rm *.txt")
        XCTAssertFalse(exists("a.txt"))
        XCTAssertTrue(exists("c.md"))
    }

    func testTilde() {
        run("mkdir d")
        run("cd d")
        run("touch ~/top")
        XCTAssertTrue(exists("top"))
        XCTAssertEqual(run("echo ~"), shell.home.path + "\n")
    }

    func testSyntaxErrors() {
        XCTAssertTrue(run("echo 'oops").contains("unterminated quote"))
        XCTAssertTrue(run("| ls").contains("syntax error"))
        XCTAssertTrue(run("echo >").contains("syntax error"))
        XCTAssertEqual(status("echo &&"), 2)
    }

    func testHistory() {
        run("echo 1"); run("echo 1"); run("echo 2"); run("   ")
        XCTAssertEqual(shell.history, ["echo 1", "echo 2"])
        XCTAssertTrue(run("history").contains("echo 2"))
    }

    func testPromptShowsPathAndStatus() {
        XCTAssertEqual(ANSI.strip(shell.prompt), "~ $ ")
        run("mkdir src"); run("cd src")
        XCTAssertEqual(ANSI.strip(shell.prompt), "~/src $ ")
        run("nope")
        XCTAssertTrue(shell.prompt.contains(ANSI.red("$")))
    }

    func testCompletion() {
        run("mkdir Documents2"); write("notes.txt", "")
        XCTAssertEqual(shell.completions(for: "mk").candidates, ["mkdir"])
        XCTAssertEqual(shell.completions(for: "cat no").candidates, ["notes.txt"])
        XCTAssertEqual(shell.completions(for: "cd Doc").candidates, ["Documents2/"])
        XCTAssertEqual(Set(shell.completions(for: "c").candidates), ["cat", "cd", "clear", "cp"])
    }

    func testParser() throws {
        let p = ShellParser(home: "/h") { $0 == "X" ? "1" : nil }
        let list = try p.parse("a 'b c' | d > f; e && g")
        XCTAssertEqual(list.items.count, 3)
        XCTAssertEqual(list.items[0].pipeline.stages.count, 2)
        XCTAssertEqual(list.items[0].pipeline.stages[0].words.map(\.text), ["a", "b c"])
        XCTAssertEqual(list.items[0].pipeline.stages[1].redirects, [Redirect(kind: .output, target: Word(text: "f"))])
        XCTAssertEqual(list.items[2].connector, .and)
        XCTAssertEqual(try p.parse("echo $X \"$X\" \\$X # comment").items[0].pipeline.stages[0].words.map(\.text),
                       ["echo", "1", "1", "$X"])
    }

    func testGlobMatcher() {
        XCTAssertTrue(Glob.match("*.txt", "a.txt"))
        XCTAssertFalse(Glob.match("*.txt", "a.md"))
        XCTAssertTrue(Glob.match("?.md", "a.md"))
        XCTAssertFalse(Glob.match("\\*", "a"))
        XCTAssertTrue(Glob.match("\\*", "*"))
        XCTAssertTrue(Glob.match("a*b*c", "aXXbYc"))
    }
}
