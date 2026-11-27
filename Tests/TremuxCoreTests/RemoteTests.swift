import Foundation
import XCTest
@testable import TremuxCore

final class FakeRemoteHost: RemoteHost {
    var remoteStatus = RemoteStatus()
    var started: [(String, URL)] = []
    var stopped = 0
    func startRemote(code: String, relay: URL) {
        started.append((code, relay))
        remoteStatus = RemoteStatus(phase: .connecting, code: code, relay: relay)
    }
    func stopRemote() {
        stopped += 1
        remoteStatus = RemoteStatus()
    }
}

final class RemoteTests: ShellTestCase {
    var host: FakeRemoteHost!

    override func setUpWithError() throws {
        try super.setUpWithError()
        host = FakeRemoteHost()
        shell.remoteHost = host
    }

    func testCodeGenerationAndNormalization() {
        for _ in 0..<200 {
            let code = RemoteCode.generate()
            XCTAssertEqual(code.count, 9)
            XCTAssertEqual(RemoteCode.normalize(code), code)
            XCTAssertNil(code.first(where: { "01OIL".contains($0) }), code)
        }
        XCTAssertEqual(RemoteCode.normalize("k7qd-m2xp"), "K7QD-M2XP")
        XCTAssertEqual(RemoteCode.normalize("K7QDM2XP"), "K7QD-M2XP")
        XCTAssertEqual(RemoteCode.normalize(" k7qd m2xp "), "K7QD-M2XP")
        XCTAssertNil(RemoteCode.normalize("short"))
        XCTAssertNil(RemoteCode.normalize("K7QD-M2XP-EXTRA"))
    }

    func testRelayURLs() {
        XCTAssertEqual(RemoteDefaults.normalizeRelay("https://example.com/")?.absoluteString, "wss://example.com")
        XCTAssertEqual(RemoteDefaults.normalizeRelay("example.com")?.absoluteString, "wss://example.com")
        XCTAssertEqual(RemoteDefaults.normalizeRelay("ws://localhost:8080")?.absoluteString, "ws://localhost:8080")
        XCTAssertNil(RemoteDefaults.normalizeRelay("wss://"))
        XCTAssertEqual(RemoteDefaults.phoneURL(relay: URL(string: "wss://r.example")!, code: "ABCD-EFGH").absoluteString,
                       "wss://r.example/phone?code=ABCD-EFGH")
        XCTAssertEqual(RemoteDefaults.relayURL.scheme, "wss")
    }

    func testMessageRoundTrip() {
        let m = RemoteMessage.result(id: "1", output: "a\n\u{1b}[1mb", status: 3, cwd: "~")
        let text = m.encoded()
        XCTAssertFalse(text.contains("command"), "nil fields are omitted: \(text)")
        XCTAssertEqual(RemoteMessage.decode(text), m)
        XCTAssertEqual(RemoteMessage.decode(#"{"type":"exec","id":"x","command":"ls"}"#), .exec(id: "x", command: "ls"))
        XCTAssertNil(RemoteMessage.decode("not json"))
    }

    func testProtocolHandler() {
        XCTAssertEqual(RemoteProtocol.handle(#"{"type":"waiting","peer":"controller"}"#, version: "1", cwd: "~"), [.phase(.waiting)])
        XCTAssertEqual(RemoteProtocol.handle(#"{"type":"paired","peer":"controller"}"#, version: "0.2.0", cwd: "~"),
                       [.phase(.paired), .send(.hello(version: "0.2.0", cwd: "~")), .notice("controller connected")])
        XCTAssertEqual(RemoteProtocol.handle(#"{"type":"exec","id":"7","command":"pwd"}"#, version: "1", cwd: "~"),
                       [.run(id: "7", command: "pwd")])
        XCTAssertEqual(RemoteProtocol.handle(#"{"type":"exec","id":"7"}"#, version: "1", cwd: "~"),
                       [.send(.error(id: "7", message: "exec needs id and command"))])
        XCTAssertEqual(RemoteProtocol.handle(#"{"type":"peer_left","peer":"controller"}"#, version: "1", cwd: "~"),
                       [.phase(.waiting), .notice("controller disconnected")])
        if case .stop = RemoteProtocol.handle(#"{"type":"error","message":"code already in use"}"#, version: "1", cwd: "~").first {} else {
            XCTFail("code in use should stop")
        }
        XCTAssertEqual(RemoteProtocol.handle("garbage", version: "1", cwd: "~"), [])
    }

    func testExecuteBuildsResultFromShell() {
        run("mkdir proj")
        let (_, reply) = RemoteProtocol.execute(id: "a", command: "cd proj && touch f && ls", in: shell)
        XCTAssertEqual(reply.type, "result")
        XCTAssertEqual(reply.id, "a")
        XCTAssertEqual(reply.status, 0)
        XCTAssertEqual(ANSI.strip(reply.output ?? ""), "f\n")
        XCTAssertEqual(reply.cwd, "~/proj")
        let (_, bad) = RemoteProtocol.execute(id: "b", command: "nope", in: shell)
        XCTAssertEqual(bad.status, 127)
        XCTAssertEqual(bad.output, "tremux: nope: command not found\n")
        XCTAssertEqual(shell.history.last, "nope", "remote commands land in history like typed ones")
    }

    func testRemoteOnGeneratesCodeAndUsesDefaultRelay() {
        let out = run("remote on")
        XCTAssertEqual(host.started.count, 1)
        let (code, relay) = host.started[0]
        XCTAssertNotNil(RemoteCode.normalize(code))
        XCTAssertEqual(relay, RemoteDefaults.relayURL)
        XCTAssertTrue(out.contains("pairing code: \(code)"), out)
        XCTAssertTrue(run("remote status").contains(code))
    }

    func testRemoteWithExplicitCodeAndRelay() {
        XCTAssertEqual(status("remote abcd-efgh --relay https://relay.example"), 0)
        XCTAssertEqual(host.started.first?.0, "ABCD-EFGH")
        XCTAssertEqual(host.started.first?.1.absoluteString, "wss://relay.example")
    }

    func testRemoteRelayFromEnvironment() {
        run("export TREMUX_RELAY=ws://127.0.0.1:9999")
        run("remote on WXYZ-2345")
        XCTAssertEqual(host.started.first?.1.absoluteString, "ws://127.0.0.1:9999")
    }

    func testRemoteRejectsBadInputAndDoubleStart() {
        XCTAssertEqual(status("remote on nope"), 2)
        XCTAssertTrue(host.started.isEmpty)
        run("remote on")
        XCTAssertEqual(status("remote on"), 1, "already on")
        XCTAssertEqual(host.started.count, 1)
    }

    func testRemoteOff() {
        XCTAssertTrue(run("remote off").contains("already off"))
        run("remote on")
        XCTAssertTrue(run("remote off").contains("off"))
        XCTAssertEqual(host.stopped, 1)
        XCTAssertFalse(host.remoteStatus.isActive)
        XCTAssertTrue(run("remote").contains("remote: off"))
    }

    func testRemoteUnavailableWithoutHost() {
        shell.remoteHost = nil
        XCTAssertEqual(status("remote on"), 1)
    }
}
