import Foundation
import XCTest
@testable import TremuxCore

final class CommandTests: ShellTestCase {
    func testPwdStartsAtHome() {
        XCTAssertEqual(run("pwd"), shell.home.path + "\n")
        XCTAssertEqual(shell.displayPath(shell.cwd), "~")
    }

    func testEcho() {
        XCTAssertEqual(run("echo hello   world"), "hello world\n")
        XCTAssertEqual(run("echo -n hi"), "hi")
        XCTAssertEqual(run("echo 'a  b' \"c d\""), "a  b c d\n")
    }

    func testMkdirAndCd() {
        XCTAssertEqual(status("mkdir projects"), 0)
        XCTAssertEqual(status("cd projects"), 0)
        XCTAssertEqual(shell.displayPath(shell.cwd), "~/projects")
        XCTAssertEqual(run("pwd"), path("projects") + "\n")
        run("cd ..")
        XCTAssertEqual(shell.displayPath(shell.cwd), "~")
        run("cd projects")
        run("cd")
        XCTAssertEqual(shell.cwd.path, shell.home.path)
        run("cd -")
        XCTAssertEqual(shell.displayPath(shell.cwd), "~/projects")
    }

    func testMkdirErrors() {
        XCTAssertEqual(status("mkdir a/b/c"), 1)
        XCTAssertEqual(status("mkdir -p a/b/c"), 0)
        XCTAssertTrue(exists("a/b/c"))
        XCTAssertTrue(run("mkdir a").contains("File exists"))
        XCTAssertEqual(status("mkdir -p a"), 0)
    }

    func testCdErrors() {
        XCTAssertTrue(run("cd nope").contains("No such file or directory"))
        write("file.txt", "x")
        XCTAssertTrue(run("cd file.txt").contains("Not a directory"))
        XCTAssertEqual(shell.cwd.path, shell.home.path)
    }

    func testTouchAndLs() {
        run("touch b.txt a.txt")
        run("mkdir docs")
        run("touch .hidden")
        XCTAssertEqual(run("ls"), "a.txt  b.txt  docs\n") // terminal → columns
        XCTAssertEqual(run("ls | cat"), "a.txt\nb.txt\ndocs\n") // piped → one per line
        XCTAssertEqual(run("ls -1"), "a.txt\nb.txt\ndocs\n")
        XCTAssertTrue(run("ls -a").contains(".hidden"))
        XCTAssertFalse(run("ls").contains(".hidden"))
        XCTAssertEqual(run("ls docs"), "")
        XCTAssertTrue(run("ls missing").contains("No such file or directory"))
        XCTAssertEqual(status("ls missing"), 2)
    }

    func testLsLong() {
        write("f.txt", "12345")
        let out = run("ls -l")
        XCTAssertTrue(out.hasPrefix("-rw"), out)
        XCTAssertTrue(out.contains(" 5 "), out)
        XCTAssertTrue(out.hasSuffix("f.txt\n"), out)
    }

    func testLsColumnsOnTerminal() {
        for n in ["one", "two", "three", "four"] { write(n, "") }
        mkdirSilently("dir")
        let inv = CommandInvocation(name: "ls", arguments: [], stdin: nil, shell: shell, isTerminal: true)
        XCTAssertEqual(LsCommand().run(inv), 0)
        XCTAssertTrue(inv.stdout.contains(ANSI.boldBlue("dir")), "directories are blue on a terminal")
        XCTAssertEqual(ANSI.strip(inv.stdout).split(separator: "\n").count, 1, "fits on one 80-col row")
    }

    private func mkdirSilently(_ name: String) { run("mkdir \(name)") }

    func testCat() {
        write("a.txt", "alpha\n")
        write("b.txt", "beta\n")
        XCTAssertEqual(run("cat a.txt b.txt"), "alpha\nbeta\n")
        XCTAssertEqual(run("cat -n a.txt"), "     1\talpha\n")
        XCTAssertTrue(run("cat nope").contains("No such file"))
        run("mkdir d")
        XCTAssertTrue(run("cat d").contains("Is a directory"))
    }

    func testRm() {
        write("f", "x")
        XCTAssertEqual(status("rm f"), 0)
        XCTAssertFalse(exists("f"))
        XCTAssertEqual(status("rm f"), 1)
        XCTAssertEqual(status("rm -f f"), 0)
        run("mkdir -p d/e")
        XCTAssertTrue(run("rm d").contains("Is a directory"))
        XCTAssertEqual(status("rm -rf d"), 0)
        XCTAssertFalse(exists("d"))
    }

    func testRmRefusesHome() {
        write("keep", "x")
        XCTAssertEqual(status("rm -rf ~"), 1)
        XCTAssertEqual(status("rm -rf ."), 1)
        XCTAssertTrue(exists("keep"))
    }

    func testCp() {
        write("a", "data")
        XCTAssertEqual(status("cp a b"), 0)
        XCTAssertEqual(contents("b"), "data")
        write("a", "new")
        XCTAssertEqual(status("cp a b"), 0, "overwrites")
        XCTAssertEqual(contents("b"), "new")
        run("mkdir dir")
        run("cp a b dir")
        XCTAssertEqual(contents("dir/a"), "new")
        XCTAssertEqual(contents("dir/b"), "new")
        XCTAssertTrue(run("cp dir dir2").contains("-r not specified"))
        XCTAssertEqual(status("cp -r dir dir2"), 0)
        XCTAssertEqual(contents("dir2/a"), "new")
        XCTAssertTrue(run("cp a").contains("missing destination"))
        XCTAssertTrue(run("cp a b nodir").contains("is not a directory"))
    }

    func testMv() {
        write("a", "1")
        XCTAssertEqual(status("mv a b"), 0)
        XCTAssertFalse(exists("a"))
        XCTAssertEqual(contents("b"), "1")
        run("mkdir d")
        run("mv b d")
        XCTAssertEqual(contents("d/b"), "1")
        run("mv d e")
        XCTAssertEqual(contents("e/b"), "1")
        XCTAssertTrue(run("mv nope x").contains("No such file"))
        XCTAssertTrue(run("mv e e/sub").contains("subdirectory of itself"))
    }

    func testClearEmitsEscape() {
        XCTAssertEqual(shell.execute("clear").output, ANSI.clearScreen)
    }

    func testHelpListsEveryRequiredCommand() {
        let out = run("help")
        for cmd in ["ls", "cd", "pwd", "cat", "echo", "mkdir", "rm", "cp", "mv", "touch", "clear", "help"] {
            XCTAssertTrue(out.contains("  \(cmd) "), "help should list \(cmd)")
        }
        XCTAssertTrue(run("help ls").contains("usage: ls"))
        XCTAssertEqual(status("help nope"), 1)
    }

    func testUnknownCommand() {
        let r = shell.execute("frobnicate")
        XCTAssertEqual(r.status, 127)
        XCTAssertEqual(r.output, "tremux: frobnicate: command not found\n")
    }

    func testExportAndVariables() {
        run("export GREETING=hi")
        XCTAssertEqual(run("echo $GREETING ${GREETING}!"), "hi hi!\n")
        XCTAssertEqual(run("echo '$GREETING'"), "$GREETING\n")
        run("unset GREETING")
        XCTAssertEqual(run("echo [$GREETING]"), "[]\n")
    }

    func testExitRequestsNewSession() {
        XCTAssertTrue(shell.execute("exit").exitRequested)
        XCTAssertFalse(shell.execute("echo").exitRequested)
    }

    func testPlugInCommand() {
        struct Hello: ShellCommand {
            let name = "hello"
            let summary = "greet"
            func run(_ io: CommandInvocation) -> Int32 {
                io.print("hello, \(io.arguments.first ?? "world")")
                return 0
            }
        }
        struct Pack: CommandPackage {
            let packageName = "greetings"
            var commands: [ShellCommand] { [Hello()] }
        }
        shell.registry.install(Pack())
        XCTAssertEqual(run("hello tremux"), "hello, tremux\n")
        XCTAssertTrue(run("help").contains("hello"))
        XCTAssertTrue(run("pkg list-installed").contains("greetings"))
    }
}
