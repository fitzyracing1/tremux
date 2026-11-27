import Foundation

/// Applies a sticky Ctrl modifier (from the extra-keys row) to typed input.
public enum ControlKey {
    /// Map the first byte of `bytes` to its control code: `c` → 0x03, `[` → ESC, etc.
    /// Returns the input unchanged when the key has no control mapping.
    public static func apply(to bytes: [UInt8]) -> [UInt8] {
        guard let first = bytes.first else { return bytes }
        var b = first
        if b >= 0x61 && b <= 0x7a { b -= 0x20 } // lowercase → uppercase
        let mapped: UInt8?
        switch b {
        case 0x40...0x5f: mapped = b - 0x40 // @ A-Z [ \ ] ^ _
        case 0x20: mapped = 0x00            // Ctrl-Space → NUL
        case 0x3f: mapped = 0x7f            // Ctrl-? → DEL
        default: mapped = nil
        }
        guard let m = mapped else { return bytes }
        return [m] + bytes.dropFirst()
    }
}

/// A readline-style line editor for a terminal without a pty.
///
/// iOS has no pseudo-terminal line discipline we can lean on, so Tremux does
/// its own: it consumes raw key bytes from the terminal view and returns the
/// bytes to echo plus completed lines.
public final class LineEditor {
    public enum Event: Equatable {
        /// Bytes to write to the terminal (echo, redraws, bells).
        case output(String)
        /// The user pressed Enter; run this line.
        case submit(String)
        /// Ctrl-C: the line was abandoned.
        case interrupt
        /// Ctrl-L: clear the screen and redraw the prompt.
        case clearScreen
        /// Ctrl-D on an empty line.
        case endOfInput
    }

    public private(set) var buffer: [Character] = []
    public private(set) var cursor = 0
    public var prompt: String = "$ "
    /// Supplies history (oldest first) for ↑/↓.
    public var historyProvider: () -> [String] = { [] }
    /// Supplies tab-completion: given text before the cursor, returns (word, candidates).
    public var completionProvider: ((String) -> (word: String, candidates: [String]))?

    private var historyIndex: Int? = nil
    private var savedLine: [Character] = []
    private var escState: [UInt8]? = nil
    private var utf8Pending: [UInt8] = []

    public init() {}

    public var line: String { String(buffer) }

    /// Reset after a line was submitted or interrupted.
    public func reset() {
        buffer = []; cursor = 0; historyIndex = nil; savedLine = []; escState = nil; utf8Pending = []
    }

    public func feed(_ bytes: [UInt8]) -> [Event] {
        var events: [Event] = []
        var out = ""
        func flushOut() { if !out.isEmpty { events.append(.output(out)); out = "" } }

        for byte in bytes {
            if var esc = escState {
                esc.append(byte)
                if esc.count == 1 {
                    if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "O") { escState = esc; continue }
                    // ESC followed by an ordinary key (Alt-key): drop the ESC, handle the key.
                    escState = nil
                } else if byte >= 0x40 && byte <= 0x7e {
                    escState = nil
                    out += handleEscape(esc)
                    continue
                } else {
                    escState = esc.count > 8 ? nil : esc
                    continue
                }
            }

            switch byte {
            case 0x1b:
                escState = []
            case 0x0d, 0x0a:
                let submitted = line
                out += "\r\n"
                flushOut()
                events.append(.submit(submitted))
                reset()
            case 0x7f, 0x08:
                if cursor > 0 {
                    buffer.remove(at: cursor - 1); cursor -= 1
                    out += redrawTail(backspace: true)
                }
            case 0x03: // Ctrl-C
                out += "^C\r\n"
                flushOut()
                events.append(.interrupt)
                reset()
            case 0x04: // Ctrl-D
                if buffer.isEmpty { flushOut(); events.append(.endOfInput) }
                else if cursor < buffer.count { buffer.remove(at: cursor); out += redraw() }
            case 0x0c: // Ctrl-L
                flushOut()
                events.append(.clearScreen)
            case 0x01: cursor = 0; out += redraw()                 // Ctrl-A
            case 0x05: cursor = buffer.count; out += redraw()      // Ctrl-E
            case 0x02: if cursor > 0 { cursor -= 1; out += ANSI.cursorLeft(1) } // Ctrl-B
            case 0x06: if cursor < buffer.count { cursor += 1; out += "\u{1b}[C" } // Ctrl-F
            case 0x0b: buffer.removeSubrange(cursor...); out += redraw()      // Ctrl-K
            case 0x15: buffer.removeSubrange(..<cursor); cursor = 0; out += redraw() // Ctrl-U
            case 0x17: // Ctrl-W
                var i = cursor
                while i > 0 && buffer[i - 1] == " " { i -= 1 }
                while i > 0 && buffer[i - 1] != " " { i -= 1 }
                buffer.removeSubrange(i..<cursor); cursor = i; out += redraw()
            case 0x09: // Tab
                out += complete()
            default:
                if byte < 0x20 { continue } // ignore other control codes
                utf8Pending.append(byte)
                guard let s = String(bytes: utf8Pending, encoding: .utf8) else {
                    if utf8Pending.count >= 4 { utf8Pending = [] } // invalid; drop
                    continue
                }
                utf8Pending = []
                out += insert(s)
            }
        }
        flushOut()
        return events
    }

    // MARK: - Editing primitives

    private func insert(_ s: String) -> String {
        let chars = Array(s)
        buffer.insert(contentsOf: chars, at: cursor)
        cursor += chars.count
        if cursor == buffer.count { return s } // fast path: typing at end of line
        return redraw()
    }

    /// Rewrite the whole line and put the cursor back where it belongs.
    private func redraw() -> String {
        "\r" + prompt + String(buffer) + ANSI.eraseToEOL + ANSI.cursorLeft(buffer.count - cursor)
    }

    private func redrawTail(backspace: Bool) -> String {
        if cursor == buffer.count { return "\u{8} \u{8}" }
        return redraw()
    }

    private func setLine(_ chars: [Character]) -> String {
        buffer = chars; cursor = chars.count
        return redraw()
    }

    private func handleEscape(_ seq: [UInt8]) -> String {
        guard let final = seq.last else { return "" }
        let params = String(decoding: seq.dropFirst().dropLast(), as: UTF8.self)
        switch final {
        case UInt8(ascii: "A"): return historyStep(-1)
        case UInt8(ascii: "B"): return historyStep(+1)
        case UInt8(ascii: "C"):
            if cursor < buffer.count { cursor += 1; return "\u{1b}[C" }
        case UInt8(ascii: "D"):
            if cursor > 0 { cursor -= 1; return ANSI.cursorLeft(1) }
        case UInt8(ascii: "H"): cursor = 0; return redraw()
        case UInt8(ascii: "F"): cursor = buffer.count; return redraw()
        case UInt8(ascii: "~"):
            switch params {
            case "1", "7": cursor = 0; return redraw()
            case "4", "8": cursor = buffer.count; return redraw()
            case "3":
                if cursor < buffer.count { buffer.remove(at: cursor); return redraw() }
            default: break
            }
        default: break
        }
        return ""
    }

    private func historyStep(_ delta: Int) -> String {
        let history = historyProvider()
        guard !history.isEmpty else { return "" }
        let current = historyIndex ?? history.count
        let next = current + delta
        if next < 0 { return "\u{7}" }
        if next >= history.count {
            guard historyIndex != nil else { return "" }
            historyIndex = nil
            return setLine(savedLine)
        }
        if historyIndex == nil { savedLine = buffer }
        historyIndex = next
        return setLine(Array(history[next]))
    }

    private func complete() -> String {
        guard let provider = completionProvider else { return "" }
        let before = String(buffer[..<cursor])
        let (word, candidates) = provider(before)
        guard !candidates.isEmpty else { return "\u{7}" }
        if candidates.count == 1 {
            let c = candidates[0]
            let suffix = String(c.dropFirst(word.count)) + (c.hasSuffix("/") ? "" : " ")
            return insert(suffix)
        }
        let common = Self.commonPrefix(candidates)
        if common.count > word.count {
            return insert(String(common.dropFirst(word.count)))
        }
        // Ambiguous: list the options below, then redraw the prompt and line.
        let names = candidates.map { c -> String in
            if let slash = c.dropLast().lastIndex(of: "/") { return String(c[c.index(after: slash)...]) }
            return c
        }
        return "\r\n" + names.joined(separator: "  ") + "\r\n" + redraw()
    }

    static func commonPrefix(_ strings: [String]) -> String {
        guard var prefix = strings.first.map(Array.init) else { return "" }
        for s in strings.dropFirst() {
            let a = Array(s)
            var n = 0
            while n < prefix.count && n < a.count && prefix[n] == a[n] { n += 1 }
            prefix = Array(prefix[..<n])
        }
        return String(prefix)
    }
}
