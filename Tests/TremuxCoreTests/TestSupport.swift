import Foundation
import XCTest
@testable import TremuxCore

/// Base class giving each test a fresh temporary home directory.
class ShellTestCase: XCTestCase {
    var home: URL!
    var shell: Shell!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("tremux-tests-\(UUID().uuidString)", isDirectory: true)
        shell = Shell(home: home)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    /// Run a line and return its output with colors stripped.
    @discardableResult
    func run(_ line: String, file: StaticString = #filePath, lineNo: UInt = #line) -> String {
        ANSI.strip(shell.execute(line).output)
    }

    func status(_ line: String) -> Int32 { shell.execute(line).status }

    func path(_ rel: String) -> String { shell.home.appendingPathComponent(rel).path }

    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: path(rel)) }

    func contents(_ rel: String) -> String? {
        FileManager.default.contents(atPath: path(rel)).map { String(decoding: $0, as: UTF8.self) }
    }

    func write(_ rel: String, _ text: String) {
        _ = FileManager.default.createFile(atPath: path(rel), contents: Data(text.utf8))
    }
}
