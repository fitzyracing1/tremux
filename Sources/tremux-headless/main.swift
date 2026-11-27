// tremux-headless: runs the real TremuxCore shell + remote protocol outside iOS,
// connected to a relay as the "phone". Used to test remote mode end to end from
// a Mac or Linux box:  swift run tremux-headless [CODE] [--relay URL] [--home DIR]
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import TremuxCore

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
let relay = option("--relay").flatMap(RemoteDefaults.normalizeRelay) ?? RemoteDefaults.relayURL
let homePath = option("--home") ?? FileManager.default.temporaryDirectory.appendingPathComponent("tremux-headless-home").path
let code = args.first.flatMap(RemoteCode.normalize) ?? RemoteCode.generate()

let shell = Shell(home: URL(fileURLWithPath: homePath))
let task = URLSession.shared.webSocketTask(with: RemoteDefaults.phoneURL(relay: relay, code: code))
print("tremux-headless: code \(code), relay \(relay.absoluteString), home \(shell.home.path)")
fflush(stdout)

func send(_ m: RemoteMessage) {
    task.send(.string(m.encoded())) { if let e = $0 { print("send error: \(e)") } }
}

func receive() {
    task.receive { result in
        switch result {
        case .failure(let error):
            print("tremux-headless: disconnected: \(error)")
            exit(1)
        case .success(let message):
            var text = ""
            switch message {
            case .string(let s): text = s
            case .data(let d): text = String(decoding: d, as: UTF8.self)
            @unknown default: break
            }
            for action in RemoteProtocol.handle(text, version: "headless", cwd: shell.displayPath(shell.cwd)) {
                switch action {
                case .send(let m): send(m)
                case .phase(let p): print("phase: \(p.rawValue)")
                case .notice(let n): print("notice: \(n)")
                case .stop(let r): print("stop: \(r)"); exit(2)
                case .run(let id, let command):
                    print("[remote] \(shell.displayPath(shell.cwd)) $ \(command)")
                    let (result, reply) = RemoteProtocol.execute(id: id, command: command, in: shell)
                    print(ANSI.strip(result.output), terminator: "")
                    send(reply)
                }
            }
            fflush(stdout)
            receive()
        }
    }
}

task.resume()
receive()
RunLoop.main.run()
