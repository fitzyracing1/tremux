/// Tiny helpers for ANSI/VT100 escape sequences.
public enum ANSI {
    public static let esc = "\u{1b}"
    public static let reset = "\u{1b}[0m"
    /// Clear screen, scrollback, and home the cursor.
    public static let clearScreen = "\u{1b}[H\u{1b}[2J\u{1b}[3J"
    /// Erase from the cursor to the end of the line.
    public static let eraseToEOL = "\u{1b}[K"

    public static func sgr(_ code: String, _ text: String) -> String { "\u{1b}[\(code)m\(text)\u{1b}[0m" }
    public static func bold(_ t: String) -> String { sgr("1", t) }
    public static func red(_ t: String) -> String { sgr("31", t) }
    public static func green(_ t: String) -> String { sgr("32", t) }
    public static func yellow(_ t: String) -> String { sgr("33", t) }
    public static func blue(_ t: String) -> String { sgr("34", t) }
    public static func magenta(_ t: String) -> String { sgr("35", t) }
    public static func cyan(_ t: String) -> String { sgr("36", t) }
    public static func boldBlue(_ t: String) -> String { sgr("1;34", t) }
    public static func boldGreen(_ t: String) -> String { sgr("1;32", t) }

    public static func cursorLeft(_ n: Int) -> String { n > 0 ? "\u{1b}[\(n)D" : "" }

    /// Remove SGR/CSI escape sequences (useful in tests).
    public static func strip(_ s: String) -> String {
        var out = ""
        var it = s.makeIterator()
        while let c = it.next() {
            if c == "\u{1b}" {
                guard let n = it.next() else { break }
                if n == "[" {
                    while let d = it.next() {
                        if let a = d.asciiValue, a >= 0x40 && a <= 0x7e { break }
                    }
                }
                continue
            }
            out.append(c)
        }
        return out
    }
}
