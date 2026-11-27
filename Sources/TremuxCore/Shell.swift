import Foundation

/// The result of running one line of input.
public struct ShellResult: Equatable {
    /// Everything the line printed (stdout and stderr), using `\n` line endings.
    public var output: String
    /// Exit status of the last pipeline that ran.
    public var status: Int32
    /// True when the user ran `exit`; the host should start a fresh session.
    public var exitRequested: Bool = false
}

/// An in-process shell that runs `ShellCommand`s against the app sandbox.
///
/// There is no `fork()`/`exec()` on stock iOS, so this is not a wrapper around
/// `/bin/sh`: the parser, pipes, redirects and every command are implemented
/// in Swift and run inside the app process.
public final class Shell {
    /// The user's home directory (the app's Documents folder on iOS).
    public let home: URL
    /// The current working directory.
    public private(set) var cwd: URL
    /// Environment variables visible to `$VAR` expansion and `env`.
    public var environment: [String: String]
    /// The commands this shell can run.
    public let registry: CommandRegistry
    /// Previously executed lines, oldest first.
    public private(set) var history: [String] = []
    /// Status of the last line (`$?`).
    public private(set) var lastStatus: Int32 = 0

    /// The app's remote-mode transport, if this build has one (see `RemoteHost`).
    public weak var remoteHost: RemoteHost?

    /// Set by the `exit` command.
    var exitRequested = false

    public let fileManager = FileManager.default

    public init(home: URL, registry: CommandRegistry = .standard()) {
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let resolvedHome = home.resolvingSymlinksInPath().standardizedFileURL
        self.home = resolvedHome
        self.cwd = resolvedHome
        self.registry = registry
        self.environment = [
            "HOME": resolvedHome.path,
            "PWD": resolvedHome.path,
            "USER": "mobile",
            "SHELL": "tremux",
            "TERM": "xterm-256color",
            "LANG": "en_US.UTF-8",
        ]
    }

    // MARK: - Paths

    /// Resolve a path typed by the user. Relative paths are relative to `cwd`.
    public func resolve(_ path: String) -> URL {
        var path = path
        if path == "~" { path = home.path }
        else if path.hasPrefix("~/") { path = home.path + path.dropFirst(1) }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : cwd.appendingPathComponent(path)
        return url.standardizedFileURL
    }

    /// Show a path the way a prompt would: `~` for home.
    public func displayPath(_ url: URL) -> String {
        let p = url.standardizedFileURL.path
        if p == home.path { return "~" }
        if p.hasPrefix(home.path + "/") { return "~" + p.dropFirst(home.path.count) }
        return p
    }

    public func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public func exists(_ url: URL) -> Bool { fileManager.fileExists(atPath: url.path) }

    /// Change directory. Returns an error message on failure.
    @discardableResult
    public func changeDirectory(to path: String) -> String? {
        let target = resolve(path)
        guard exists(target) else { return "\(path): No such file or directory" }
        guard isDirectory(target) else { return "\(path): Not a directory" }
        if let prev = environment["PWD"] { environment["OLDPWD"] = prev }
        cwd = target
        environment["PWD"] = target.path
        return nil
    }

    // MARK: - Prompt

    /// The Termux-style prompt, e.g. `~ $ `, with ANSI colors.
    public var prompt: String {
        let dollar = lastStatus == 0 ? ANSI.green("$") : ANSI.red("$")
        return ANSI.boldBlue(displayPath(cwd)) + " " + dollar + " "
    }

    // MARK: - Execution

    /// Parse and run one line of input.
    @discardableResult
    public func execute(_ line: String) -> ShellResult {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && history.last != trimmed { history.append(trimmed) }

        let parser = ShellParser(home: home.path) { [unowned self] name in
            name == "?" ? String(self.lastStatus) : self.environment[name]
        }
        let parts: [(connector: Connector, text: String)]
        do {
            parts = try ShellParser.splitList(line)
        } catch {
            lastStatus = 2
            return ShellResult(output: "tremux: \(error)\n", status: 2)
        }

        var output = ""
        var status = lastStatus
        exitRequested = false
        for part in parts {
            switch part.connector {
            case .and where status != 0: continue
            case .or where status == 0: continue
            default: break
            }
            // Parse (and expand variables) only now, so `$?` sees the previous status.
            do {
                for item in try parser.parse(part.text).items {
                    status = run(item.pipeline, output: &output)
                    lastStatus = status
                }
            } catch {
                output += "tremux: \(error)\n"
                status = 2
                lastStatus = 2
                break
            }
            if exitRequested { break }
        }
        return ShellResult(output: output, status: status, exitRequested: exitRequested)
    }

    private func run(_ pipeline: Pipeline, output: inout String) -> Int32 {
        var input: String? = nil
        var status: Int32 = 0
        for (index, stage) in pipeline.stages.enumerated() {
            let isLast = index == pipeline.stages.count - 1
            let argv = stage.words.flatMap(expand)
            var stdin = input
            var outTarget: (URL, Bool)? = nil // (file, append)
            var redirectFailed = false

            for r in stage.redirects {
                let url = resolve(r.target.text)
                switch r.kind {
                case .input:
                    guard let data = fileManager.contents(atPath: url.path) else {
                        output += "tremux: \(r.target.text): No such file or directory\n"
                        redirectFailed = true; break
                    }
                    stdin = String(decoding: data, as: UTF8.self)
                case .output, .append:
                    if isDirectory(url) {
                        output += "tremux: \(r.target.text): Is a directory\n"
                        redirectFailed = true; break
                    }
                    // Like sh: the file is created/truncated before the command runs.
                    if r.kind == .output || !exists(url) {
                        if !fileManager.createFile(atPath: url.path, contents: Data()) {
                            output += "tremux: \(r.target.text): No such file or directory\n"
                            redirectFailed = true; break
                        }
                    }
                    outTarget = (url, r.kind == .append)
                }
                if redirectFailed { break }
            }
            if redirectFailed { status = 1; input = ""; continue }

            var stdout = ""
            if let name = argv.first {
                if let command = registry.command(named: name) {
                    let invocation = CommandInvocation(name: name, arguments: Array(argv.dropFirst()), stdin: stdin, shell: self,
                                                       isTerminal: isLast && outTarget == nil)
                    status = command.run(invocation)
                    output += invocation.stderr
                    stdout = invocation.stdout
                } else {
                    output += "tremux: \(name): command not found\n"
                    status = 127
                }
            } else {
                status = 0
            }

            if let (url, append) = outTarget {
                if append, let handle = try? FileHandle(forWritingTo: url) {
                    handle.seekToEndOfFile()
                    handle.write(Data(stdout.utf8))
                    handle.closeFile()
                } else {
                    try? Data(stdout.utf8).write(to: url)
                }
                stdout = ""
            }

            if isLast { output += stdout } else { input = stdout }
        }
        return status
    }

    /// Expand a glob word into matching paths; non-glob words pass through.
    func expand(_ word: Word) -> [String] {
        guard word.isGlob else { return [word.text] }
        let pattern = word.pattern
        let dirPart: String
        let namePattern: String
        if let slash = pattern.lastIndex(of: "/") {
            dirPart = String(pattern[...slash])
            namePattern = String(pattern[pattern.index(after: slash)...])
        } else {
            dirPart = ""
            namePattern = pattern
        }
        // Only the last component may contain wildcards in this implementation.
        let literalDir = dirPart.replacingOccurrences(of: "\\", with: "")
        let dirURL = literalDir.isEmpty ? cwd : resolve(literalDir)
        guard !namePattern.isEmpty,
              let entries = try? fileManager.contentsOfDirectory(atPath: dirURL.path) else { return [word.text] }
        let showHidden = namePattern.hasPrefix(".")
        let matches = entries
            .filter { showHidden || !$0.hasPrefix(".") }
            .filter { Glob.match(namePattern, $0) }
            .sorted()
            .map { literalDir + $0 }
        return matches.isEmpty ? [word.text] : matches
    }

    // MARK: - Completion

    /// Tab-completion candidates for the last word of `line`.
    /// Returns the word being completed and full replacement candidates for it.
    public func completions(for line: String) -> (word: String, candidates: [String]) {
        let word: String
        if let lastSpace = line.lastIndex(where: { $0 == " " || $0 == "|" || $0 == ";" || $0 == ">" || $0 == "<" || $0 == "&" }) {
            word = String(line[line.index(after: lastSpace)...])
        } else {
            word = line
        }
        let before = line.dropLast(word.count).trimmingCharacters(in: .whitespaces)
        let isCommandPosition = before.isEmpty || before.hasSuffix("|") || before.hasSuffix(";") || before.hasSuffix("&&")

        if isCommandPosition && !word.contains("/") {
            return (word, registry.names.filter { $0.hasPrefix(word) })
        }

        let dirPart: String
        let namePrefix: String
        if let slash = word.lastIndex(of: "/") {
            dirPart = String(word[...slash])
            namePrefix = String(word[word.index(after: slash)...])
        } else {
            dirPart = ""
            namePrefix = word
        }
        let dirURL = dirPart.isEmpty ? cwd : resolve(dirPart)
        guard let entries = try? fileManager.contentsOfDirectory(atPath: dirURL.path) else { return (word, []) }
        let candidates = entries
            .filter { $0.hasPrefix(namePrefix) && (namePrefix.hasPrefix(".") || !$0.hasPrefix(".")) }
            .sorted()
            .map { name -> String in
                let full = dirPart + name
                return isDirectory(dirURL.appendingPathComponent(name)) ? full + "/" : full
            }
        return (word, candidates)
    }
}
