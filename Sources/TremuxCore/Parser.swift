import Foundation

/// One shell word after quote removal and `$VAR` / `~` expansion.
public struct Word: Equatable {
    /// The expanded text.
    public var text: String
    /// True when the word contains an *unquoted* `*` or `?` and should be globbed.
    public var isGlob: Bool
    /// Glob pattern: like `text`, but quoted glob characters are backslash-escaped.
    public var pattern: String

    public init(text: String, isGlob: Bool = false, pattern: String? = nil) {
        self.text = text
        self.isGlob = isGlob
        self.pattern = pattern ?? text
    }
}

public struct Redirect: Equatable {
    public enum Kind: Equatable { case output, append, input }
    public var kind: Kind
    public var target: Word
}

public struct SimpleCommand: Equatable {
    public var words: [Word] = []
    public var redirects: [Redirect] = []
}

public struct Pipeline: Equatable {
    public var stages: [SimpleCommand] = []
}

/// How a pipeline is chained to the previous one: `;`, `&&` or `||`.
public enum Connector: Equatable { case sequence, and, or }

public struct CommandList: Equatable {
    public var items: [(connector: Connector, pipeline: Pipeline)] = []

    public static func == (lhs: CommandList, rhs: CommandList) -> Bool {
        lhs.items.count == rhs.items.count &&
            zip(lhs.items, rhs.items).allSatisfy { $0.connector == $1.connector && $0.pipeline == $1.pipeline }
    }
}

public enum ParseError: Error, Equatable, CustomStringConvertible {
    case unterminatedQuote
    case unexpectedToken(String)
    case missingRedirectTarget(String)

    public var description: String {
        switch self {
        case .unterminatedQuote: return "syntax error: unterminated quote"
        case .unexpectedToken(let t): return "syntax error near unexpected token `\(t)'"
        case .missingRedirectTarget(let op): return "syntax error: expected a file name after `\(op)'"
        }
    }
}

/// A small POSIX-flavoured shell parser.
///
/// Supports: single and double quotes, backslash escapes, `$VAR`, `${VAR}`,
/// `$?`, leading `~`, `#` comments, pipes `|`, redirects `>`, `>>`, `<`,
/// and command lists with `;`, `&&`, `||`.
public struct ShellParser {
    enum Token: Equatable {
        case word(Word)
        case op(String)
    }

    /// Looks up a variable (`HOME`, `?`, ...). Unknown variables expand to "".
    public var lookup: (String) -> String?
    /// Value substituted for a leading `~`.
    public var home: String

    public init(home: String, lookup: @escaping (String) -> String?) {
        self.home = home
        self.lookup = lookup
    }

    public func parse(_ line: String) throws -> CommandList {
        let tokens = try tokenize(line)
        var list = CommandList()
        var pipeline = Pipeline()
        var command = SimpleCommand()
        var connector = Connector.sequence
        var i = 0

        func finishCommand(_ op: String) throws {
            if command.words.isEmpty && command.redirects.isEmpty { throw ParseError.unexpectedToken(op) }
            pipeline.stages.append(command)
            command = SimpleCommand()
        }

        while i < tokens.count {
            switch tokens[i] {
            case .word(let w):
                command.words.append(w)
            case .op(let op):
                switch op {
                case ">", ">>", "<":
                    guard i + 1 < tokens.count, case .word(let target) = tokens[i + 1] else {
                        throw ParseError.missingRedirectTarget(op)
                    }
                    let kind: Redirect.Kind = op == ">" ? .output : (op == ">>" ? .append : .input)
                    command.redirects.append(Redirect(kind: kind, target: target))
                    i += 1
                case "|":
                    try finishCommand(op)
                case ";", "&&", "||":
                    if command.words.isEmpty && command.redirects.isEmpty && pipeline.stages.isEmpty {
                        // Allow a trailing/duplicate `;`, but not a dangling `&&`/`||`.
                        if op == ";" { i += 1; continue }
                        throw ParseError.unexpectedToken(op)
                    }
                    try finishCommand(op)
                    list.items.append((connector, pipeline))
                    pipeline = Pipeline()
                    connector = op == ";" ? .sequence : (op == "&&" ? .and : .or)
                default:
                    throw ParseError.unexpectedToken(op)
                }
            }
            i += 1
        }

        if !command.words.isEmpty || !command.redirects.isEmpty {
            pipeline.stages.append(command)
        } else if !pipeline.stages.isEmpty {
            // `ls |` with nothing after the pipe.
            throw ParseError.unexpectedToken("newline")
        } else if connector != .sequence {
            throw ParseError.unexpectedToken("newline")
        }
        if !pipeline.stages.isEmpty { list.items.append((connector, pipeline)) }
        return list
    }

    /// Split a line at top-level `;`, `&&` and `||` without expanding anything,
    /// so each part can be expanded right before it runs (making `$?` and
    /// `export X=1; echo $X` behave like a real shell).
    public static func splitList(_ line: String) throws -> [(connector: Connector, text: String)] {
        let chars = Array(line)
        var parts: [(Connector, String)] = []
        var current = ""
        var connector = Connector.sequence
        var i = 0
        var atWordStart = true
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\\":
                current.append(c)
                if i + 1 < chars.count { current.append(chars[i + 1]) }
                i += 2; atWordStart = false; continue
            case "'", "\"":
                current.append(c)
                var j = i + 1
                var closed = false
                while j < chars.count {
                    current.append(chars[j])
                    if c == "\"" && chars[j] == "\\" && j + 1 < chars.count {
                        current.append(chars[j + 1]); j += 2; continue
                    }
                    if chars[j] == c { closed = true; break }
                    j += 1
                }
                if !closed { throw ParseError.unterminatedQuote }
                i = j + 1; atWordStart = false; continue
            case "#" where atWordStart:
                i = chars.count; continue
            case ";", "&", "|":
                let two = i + 1 < chars.count ? String([c, chars[i + 1]]) : ""
                if c == ";" || two == "&&" || two == "||" {
                    parts.append((connector, current))
                    current = ""
                    connector = c == ";" ? .sequence : (two == "&&" ? .and : .or)
                    i += c == ";" ? 1 : 2
                    atWordStart = true
                    continue
                }
            default: break
            }
            current.append(c)
            atWordStart = c == " " || c == "\t" || c == "|" || c == ">" || c == "<"
            i += 1
        }
        parts.append((connector, current))
        // Validate: empty parts are allowed only around `;`.
        var result: [(connector: Connector, text: String)] = []
        for (index, part) in parts.enumerated() {
            let empty = part.1.trimmingCharacters(in: .whitespaces).isEmpty
            if empty {
                let next = index + 1 < parts.count ? parts[index + 1].0 : nil
                if part.0 != .sequence { throw ParseError.unexpectedToken("newline") }
                if let n = next, n != .sequence { throw ParseError.unexpectedToken(n == .and ? "&&" : "||") }
                continue
            }
            result.append((part.0, part.1))
        }
        return result
    }

    func tokenize(_ line: String) throws -> [Token] {
        let chars = Array(line)
        var tokens: [Token] = []
        var i = 0

        var text = ""
        var pattern = ""
        var isGlob = false
        var inWord = false

        func appendLiteral(_ s: String, quoted: Bool) {
            text += s
            for c in s {
                if quoted && (c == "*" || c == "?" || c == "[" || c == "\\") { pattern.append("\\") }
                pattern.append(c)
            }
            inWord = true
        }
        func flush() {
            if inWord { tokens.append(.word(Word(text: text, isGlob: isGlob, pattern: pattern))) }
            text = ""; pattern = ""; isGlob = false; inWord = false
        }
        func readVariable() -> String {
            // chars[i] is the character right after `$`.
            guard i < chars.count else { return "$" }
            if chars[i] == "?" { i += 1; return lookup("?") ?? "0" }
            if chars[i] == "{" {
                var name = ""
                var j = i + 1
                while j < chars.count && chars[j] != "}" { name.append(chars[j]); j += 1 }
                if j < chars.count { i = j + 1; return lookup(name) ?? "" }
                return "$"
            }
            var name = ""
            while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                name.append(chars[i]); i += 1
            }
            return name.isEmpty ? "$" : (lookup(name) ?? "")
        }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case " ", "\t":
                flush(); i += 1
            case "#" where !inWord:
                i = chars.count
            case "\\":
                if i + 1 < chars.count { appendLiteral(String(chars[i + 1]), quoted: true); i += 2 } else { i += 1 }
            case "'":
                guard let end = chars[(i + 1)...].firstIndex(of: "'") else { throw ParseError.unterminatedQuote }
                appendLiteral(String(chars[(i + 1)..<end]), quoted: true)
                i = end + 1
            case "\"":
                i += 1
                var closed = false
                inWord = true
                while i < chars.count {
                    let d = chars[i]
                    if d == "\"" { closed = true; i += 1; break }
                    if d == "\\", i + 1 < chars.count, "\"\\$`".contains(chars[i + 1]) {
                        appendLiteral(String(chars[i + 1]), quoted: true); i += 2; continue
                    }
                    if d == "$" { i += 1; appendLiteral(readVariable(), quoted: true); continue }
                    appendLiteral(String(d), quoted: true); i += 1
                }
                if !closed { throw ParseError.unterminatedQuote }
            case "$":
                i += 1
                appendLiteral(readVariable(), quoted: true)
            case "~" where !inWord && (i + 1 == chars.count || chars[i + 1] == "/" || chars[i + 1] == " "):
                appendLiteral(home, quoted: true); i += 1
            case "|", "&", ";", ">", "<":
                flush()
                let two = i + 1 < chars.count ? String([c, chars[i + 1]]) : ""
                if ["&&", "||", ">>"].contains(two) {
                    tokens.append(.op(two)); i += 2
                } else if c == "&" {
                    throw ParseError.unexpectedToken("&")
                } else {
                    tokens.append(.op(String(c))); i += 1
                }
            case "*", "?":
                isGlob = true
                appendLiteral(String(c), quoted: false); i += 1
            default:
                appendLiteral(String(c), quoted: false); i += 1
            }
        }
        flush()
        return tokens
    }
}

/// Minimal glob matcher supporting `*`, `?` and backslash escapes.
public enum Glob {
    public static func match(_ pattern: String, _ name: String) -> Bool {
        let p = Array(pattern), s = Array(name)
        func m(_ pi: Int, _ si: Int) -> Bool {
            var pi = pi, si = si
            while pi < p.count {
                switch p[pi] {
                case "*":
                    // Collapse consecutive stars.
                    while pi < p.count && p[pi] == "*" { pi += 1 }
                    if pi == p.count { return true }
                    for k in si...s.count where m(pi, k) { return true }
                    return false
                case "?":
                    if si >= s.count { return false }
                    pi += 1; si += 1
                case "\\" where pi + 1 < p.count:
                    if si >= s.count || s[si] != p[pi + 1] { return false }
                    pi += 2; si += 1
                default:
                    if si >= s.count || s[si] != p[pi] { return false }
                    pi += 1; si += 1
                }
            }
            return si == s.count
        }
        return m(0, 0)
    }
}
