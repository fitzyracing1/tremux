import Foundation

// Remote mode: the phone connects *outbound* to a relay with a random pairing
// code; a controller that knows the code and the relay's secret token sends
// commands, which run in the shell exactly as if typed. See relay/README.md.
//
// This file holds the transport-independent parts (protocol messages, pairing
// codes, the `remote` command and the message handler) so they can be unit
// tested. The iOS app supplies the WebSocket transport via `RemoteHost`.

public enum RemoteDefaults {
    /// The hosted relay. Override with `remote on --relay URL` or `export TREMUX_RELAY=URL`.
    public static let relayURL = URL(string: "wss://tremux-relay-production.up.railway.app")!

    /// Normalize a relay base URL: accept http(s) and ws(s), strip trailing slashes.
    public static func normalizeRelay(_ text: String) -> URL? {
        let s = text.trimmingCharacters(in: .whitespaces)
        var scheme = "wss"
        var rest = Substring(s)
        for (prefix, mapped) in [("https://", "wss"), ("http://", "ws"), ("wss://", "wss"), ("ws://", "ws")] where s.hasPrefix(prefix) {
            scheme = mapped
            rest = s.dropFirst(prefix.count)
            break
        }
        while rest.hasSuffix("/") { rest.removeLast() }
        guard !rest.isEmpty, !rest.contains("://") else { return nil }
        let full = scheme + "://" + rest
        guard let url = URL(string: full), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// The URL the phone connects to for a given relay and code.
    public static func phoneURL(relay: URL, code: String) -> URL {
        var components = URLComponents(url: relay, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + "/phone"
        components.queryItems = [URLQueryItem(name: "code", value: code)]
        return components.url!
    }
}

/// Pairing codes look like `K7QD-M2XP`: 8 characters from an alphabet without
/// look-alikes (no 0/O, 1/I/L), about 39 bits of randomness.
public enum RemoteCode {
    static let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    public static func generate() -> String {
        var g = SystemRandomNumberGenerator()
        return generate(using: &g)
    }

    public static func generate<G: RandomNumberGenerator>(using generator: inout G) -> String {
        let chars = (0..<8).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }
        return String(chars[0..<4]) + "-" + String(chars[4..<8])
    }

    /// Accepts `k7qd-m2xp`, `K7QDM2XP`, `k7qd m2xp`; returns `K7QD-M2XP`, or nil if invalid.
    public static func normalize(_ text: String) -> String? {
        let raw = text.uppercased().filter { $0.isLetter || $0.isNumber }
        guard raw.count == 8, raw.allSatisfy({ $0.isASCII }) else { return nil }
        return String(raw.prefix(4)) + "-" + String(raw.suffix(4))
    }
}

/// One JSON message on the wire. Unused fields are omitted.
///
/// controller → phone: `{"type":"exec","id":"…","command":"ls -la"}`
/// phone → controller: `{"type":"hello","app":"Tremux","version":"0.2.0","cwd":"~"}`
///                     `{"type":"result","id":"…","output":"…","status":0,"cwd":"~"}`
///                     `{"type":"error","id":"…","message":"…"}`
/// relay → either:     `{"type":"waiting"|"paired"|"peer_left","peer":"…"}`, `{"type":"error","message":"…"}`
public struct RemoteMessage: Codable, Equatable {
    public var type: String
    public var id: String?
    public var command: String?
    public var output: String?
    public var status: Int32?
    public var cwd: String?
    public var message: String?
    public var peer: String?
    public var app: String?
    public var version: String?

    public init(type: String, id: String? = nil, command: String? = nil, output: String? = nil,
                status: Int32? = nil, cwd: String? = nil, message: String? = nil, peer: String? = nil,
                app: String? = nil, version: String? = nil) {
        self.type = type; self.id = id; self.command = command; self.output = output
        self.status = status; self.cwd = cwd; self.message = message; self.peer = peer
        self.app = app; self.version = version
    }

    public static func hello(version: String, cwd: String) -> RemoteMessage {
        RemoteMessage(type: "hello", cwd: cwd, app: "Tremux", version: version)
    }

    public static func exec(id: String, command: String) -> RemoteMessage {
        RemoteMessage(type: "exec", id: id, command: command)
    }

    public static func result(id: String, output: String, status: Int32, cwd: String) -> RemoteMessage {
        RemoteMessage(type: "result", id: id, output: output, status: status, cwd: cwd)
    }

    public static func error(id: String?, message: String) -> RemoteMessage {
        RemoteMessage(type: "error", id: id, message: message)
    }

    public func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ text: String) -> RemoteMessage? {
        try? JSONDecoder().decode(RemoteMessage.self, from: Data(text.utf8))
    }
}

public enum RemotePhase: String, Equatable {
    /// Remote mode is off; no connection exists and nothing remote can run.
    case off
    /// Opening the WebSocket to the relay.
    case connecting
    /// Connected to the relay, no controller yet.
    case waiting
    /// A controller is connected and may send commands.
    case paired
    /// The connection dropped; retrying until the user runs `remote off`.
    case reconnecting
}

public struct RemoteStatus: Equatable {
    public var phase: RemotePhase
    public var code: String?
    public var relay: URL?

    public init(phase: RemotePhase = .off, code: String? = nil, relay: URL? = nil) {
        self.phase = phase; self.code = code; self.relay = relay
    }

    public var isActive: Bool { phase != .off }

    public var summary: String {
        switch phase {
        case .off: return "off"
        case .connecting: return "connecting to relay"
        case .waiting: return "on, waiting for a controller"
        case .paired: return "on, controller connected"
        case .reconnecting: return "reconnecting"
        }
    }
}

/// Implemented by the app: owns the WebSocket and the on-screen indicator.
public protocol RemoteHost: AnyObject {
    var remoteStatus: RemoteStatus { get }
    func startRemote(code: String, relay: URL)
    func stopRemote()
}

/// What the host should do with a message from the relay.
public enum RemoteAction: Equatable {
    /// Run this command in the shell as if typed, then reply with `RemoteMessage.result`.
    case run(id: String, command: String)
    /// Send this message back.
    case send(RemoteMessage)
    /// The phase changed.
    case phase(RemotePhase)
    /// Show this line in the terminal.
    case notice(String)
    /// Close the connection without retrying (e.g. the code is taken).
    case stop(String)
}

public enum RemoteProtocol {
    /// Pure message handler: decide what to do with one text frame from the relay.
    public static func handle(_ text: String, version: String, cwd: String) -> [RemoteAction] {
        guard let msg = RemoteMessage.decode(text) else { return [] }
        switch msg.type {
        case "waiting":
            return [.phase(.waiting)]
        case "paired":
            return [.phase(.paired), .send(.hello(version: version, cwd: cwd)), .notice("controller connected")]
        case "peer_left":
            return [.phase(.waiting), .notice("controller disconnected")]
        case "exec":
            guard let id = msg.id, let command = msg.command else {
                return [.send(.error(id: msg.id, message: "exec needs id and command"))]
            }
            return [.run(id: id, command: command)]
        case "ping":
            return [.send(RemoteMessage(type: "pong", id: msg.id))]
        case "error":
            let text = msg.message ?? "unknown error"
            if text == "code already in use" { return [.stop("pairing code already in use; try `remote on` for a new code")] }
            return [.notice("relay: \(text)")]
        default:
            return []
        }
    }

    /// Run a command for the controller and build the reply.
    public static func execute(id: String, command: String, in shell: Shell) -> (ShellResult, RemoteMessage) {
        let result = shell.execute(command)
        let reply = RemoteMessage.result(id: id, output: result.output, status: result.status,
                                         cwd: shell.displayPath(shell.cwd))
        return (result, reply)
    }
}

/// `remote on [CODE] [--relay URL]`, `remote off`, `remote status`.
struct RemoteCommand: ShellCommand {
    let name = "remote"
    let summary = "let a paired computer run commands here (remote on/off/status)"
    let usage = "remote on [CODE] [--relay URL] | remote off | remote status"

    func run(_ io: CommandInvocation) -> Int32 {
        guard let host = io.shell.remoteHost else {
            io.error("remote mode is not available in this build")
            return 1
        }
        var args = io.arguments
        var relayText: String? = nil
        if let i = args.firstIndex(of: "--relay") {
            guard i + 1 < args.count else { io.error("--relay needs a URL"); return 2 }
            relayText = args[i + 1]
            args.removeSubrange(i...(i + 1))
        }
        let sub = args.first ?? "status"

        switch sub {
        case "off", "stop":
            guard host.remoteStatus.isActive else { io.print("remote: already off"); return 0 }
            host.stopRemote()
            io.print("remote: off. No more remote commands will run.")
            return 0

        case "status":
            let s = host.remoteStatus
            io.print("remote: \(s.summary)")
            if let code = s.code, s.isActive { io.print("pairing code: \(code)") }
            if let relay = s.relay, s.isActive { io.print("relay: \(relay.absoluteString)") }
            return 0

        default:
            // `remote on`, `remote on CODE`, or `remote CODE`.
            var codeArg: String? = nil
            if sub == "on" || sub == "start" { codeArg = args.dropFirst().first } else { codeArg = sub }
            if host.remoteStatus.isActive {
                io.print("remote: already \(host.remoteStatus.summary) (code \(host.remoteStatus.code ?? "?")). Use `remote off` first.")
                return 1
            }
            let code: String
            if let given = codeArg {
                guard let c = RemoteCode.normalize(given) else {
                    io.error("'\(given)' is not a pairing code (expected XXXX-XXXX)"); return 2
                }
                code = c
            } else {
                code = RemoteCode.generate()
            }
            let relaySource = relayText ?? io.shell.environment["TREMUX_RELAY"]
            let relay: URL
            if let text = relaySource {
                guard let u = RemoteDefaults.normalizeRelay(text) else { io.error("bad relay URL '\(text)'"); return 2 }
                relay = u
            } else {
                relay = RemoteDefaults.relayURL
            }
            host.startRemote(code: code, relay: relay)
            let tty = io.isTerminal
            io.print((tty ? ANSI.bold("Remote control ON") : "Remote control ON") + " - pairing code: " + (tty ? ANSI.yellow(code) : code))
            io.print("Relay: \(relay.host ?? relay.absoluteString)")
            io.print("Commands sent by the paired controller will run here and appear on screen.")
            io.print("Stop any time with `remote off` or the Stop button.")
            return 0
        }
    }
}
