import Foundation

/// The built-in commands that ship with Tremux.
public struct CoreUtilsPackage: CommandPackage {
    public let packageName = "coreutils"
    public init() {}
    public var commands: [ShellCommand] {
        [
            LsCommand(), CdCommand(), PwdCommand(), CatCommand(), EchoCommand(),
            MkdirCommand(), RmCommand(), CpCommand(), MvCommand(), TouchCommand(),
            ClearCommand(), HelpCommand(),
            EnvCommand(), ExportCommand(), UnsetCommand(), HistoryCommand(),
            WhoamiCommand(), UnameCommand(), DateCommand(), ExitCommand(), PkgCommand(),
            RemoteCommand(),
        ]
    }
}

// MARK: - Navigation

struct PwdCommand: ShellCommand {
    let name = "pwd"
    let summary = "print the current directory"
    func run(_ io: CommandInvocation) -> Int32 {
        io.print(io.shell.cwd.path)
        return 0
    }
}

struct CdCommand: ShellCommand {
    let name = "cd"
    let summary = "change the current directory"
    let usage = "cd [dir]   (no dir = home, - = previous dir)"
    func run(_ io: CommandInvocation) -> Int32 {
        var target = io.arguments.first ?? io.shell.home.path
        if target == "-" {
            guard let old = io.shell.environment["OLDPWD"] else { io.error("OLDPWD not set"); return 1 }
            target = old
            io.print(io.shell.displayPath(URL(fileURLWithPath: old)))
        }
        if let message = io.shell.changeDirectory(to: target) {
            io.error(message)
            return 1
        }
        return 0
    }
}

struct LsCommand: ShellCommand {
    let name = "ls"
    let summary = "list directory contents"
    let usage = "ls [-a] [-l] [-1] [path...]"

    func run(_ io: CommandInvocation) -> Int32 {
        let (flags, operandList) = io.parseFlags()
        let operands = operandList.isEmpty ? ["."] : operandList
        let all = flags.contains("a") || flags.contains("A")
        let long = flags.contains("l")
        let onePerLine = flags.contains("1") || !io.isTerminal
        let fm = io.shell.fileManager
        var status: Int32 = 0

        var files: [(String, URL)] = []
        var dirs: [(String, URL)] = []
        for op in operands {
            let url = io.resolve(op)
            if !io.shell.exists(url) {
                io.error("cannot access '\(op)': No such file or directory")
                status = 2
            } else if io.shell.isDirectory(url) {
                dirs.append((op, url))
            } else {
                files.append((op, url))
            }
        }

        var first = true
        if !files.isEmpty {
            emit(files, io: io, long: long, onePerLine: onePerLine)
            first = false
        }
        for (label, url) in dirs {
            guard var names = try? fm.contentsOfDirectory(atPath: url.path) else {
                io.error("cannot open directory '\(label)': Permission denied")
                status = 2
                continue
            }
            names = names.filter { all || !$0.hasPrefix(".") }.sorted { $0.lowercased() < $1.lowercased() }
            if operands.count > 1 {
                if !first { io.print() }
                io.print("\(label):")
            }
            first = false
            emit(names.map { ($0, url.appendingPathComponent($0)) }, io: io, long: long, onePerLine: onePerLine)
        }
        return status
    }

    private func decorate(_ name: String, _ url: URL, _ io: CommandInvocation) -> String {
        guard io.isTerminal else { return name }
        if io.shell.isDirectory(url) { return ANSI.boldBlue(name) }
        if let perms = (try? io.shell.fileManager.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int,
           perms & 0o111 != 0 { return ANSI.boldGreen(name) }
        return name
    }

    private func emit(_ entries: [(String, URL)], io: CommandInvocation, long: Bool, onePerLine: Bool) {
        if entries.isEmpty { return }
        if long {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "MMM dd HH:mm"
            let rows = entries.map { (name, url) -> (String, String, String, String) in
                let attrs = (try? io.shell.fileManager.attributesOfItem(atPath: url.path)) ?? [:]
                let isDir = io.shell.isDirectory(url)
                let perms = (attrs[.posixPermissions] as? Int) ?? 0
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let date = (attrs[.modificationDate] as? Date).map(formatter.string(from:)) ?? ""
                return ((isDir ? "d" : "-") + Self.permissionString(perms), String(size), date, decorate(name, url, io))
            }
            let sizeWidth = rows.map { $0.1.count }.max() ?? 1
            for r in rows {
                io.print("\(r.0) \(String(repeating: " ", count: sizeWidth - r.1.count))\(r.1) \(r.2) \(r.3)")
            }
            return
        }
        if onePerLine {
            entries.forEach { io.print(decorate($0.0, $0.1, io)) }
            return
        }
        // Column-major layout like coreutils `ls`.
        let widths = entries.map { $0.0.count }
        let colWidth = (widths.max() ?? 1) + 2
        let cols = max(1, io.columns / colWidth)
        let rows = (entries.count + cols - 1) / cols
        for r in 0..<rows {
            var line = ""
            for c in 0..<cols {
                let i = c * rows + r
                guard i < entries.count else { break }
                let (name, url) = entries[i]
                line += decorate(name, url, io)
                let isLastInRow = (c + 1) * rows + r >= entries.count
                if !isLastInRow { line += String(repeating: " ", count: colWidth - name.count) }
            }
            io.print(line)
        }
    }

    static func permissionString(_ mode: Int) -> String {
        var s = ""
        for shift in [6, 3, 0] {
            let bits = (mode >> shift) & 0o7
            s += (bits & 4 != 0 ? "r" : "-") + (bits & 2 != 0 ? "w" : "-") + (bits & 1 != 0 ? "x" : "-")
        }
        return s
    }
}

// MARK: - Files

struct CatCommand: ShellCommand {
    let name = "cat"
    let summary = "print files (or stdin)"
    let usage = "cat [-n] [file...]"
    func run(_ io: CommandInvocation) -> Int32 {
        let (flags, operands) = io.parseFlags()
        var status: Int32 = 0
        var text = ""
        for op in (operands.isEmpty ? ["-"] : operands) {
            if op == "-" { text += io.stdin ?? ""; continue }
            let url = io.resolve(op)
            if io.shell.isDirectory(url) { io.error("\(op): Is a directory"); status = 1; continue }
            guard let data = io.shell.fileManager.contents(atPath: url.path) else {
                io.error("\(op): No such file or directory"); status = 1; continue
            }
            text += String(decoding: data, as: UTF8.self)
        }
        if flags.contains("n") {
            var lines = text.components(separatedBy: "\n")
            let trailing = lines.last == ""
            if trailing { lines.removeLast() }
            text = lines.enumerated().map { String(format: "%6d\t", $0.offset + 1) + $0.element }.joined(separator: "\n")
            if trailing || !lines.isEmpty { text += "\n" }
        }
        io.write(text)
        return status
    }
}

struct EchoCommand: ShellCommand {
    let name = "echo"
    let summary = "print arguments"
    let usage = "echo [-n] [text...]"
    func run(_ io: CommandInvocation) -> Int32 {
        var args = io.arguments
        var newline = true
        if args.first == "-n" { newline = false; args.removeFirst() }
        io.write(args.joined(separator: " ") + (newline ? "\n" : ""))
        return 0
    }
}

struct MkdirCommand: ShellCommand {
    let name = "mkdir"
    let summary = "make directories"
    let usage = "mkdir [-p] dir..."
    func run(_ io: CommandInvocation) -> Int32 {
        let (flags, operands) = io.parseFlags()
        guard !operands.isEmpty else { io.error("missing operand"); return 1 }
        let parents = flags.contains("p")
        var status: Int32 = 0
        for op in operands {
            let url = io.resolve(op)
            if io.shell.exists(url) {
                if parents && io.shell.isDirectory(url) { continue }
                io.error("cannot create directory '\(op)': File exists"); status = 1; continue
            }
            do {
                try io.shell.fileManager.createDirectory(at: url, withIntermediateDirectories: parents)
            } catch {
                io.error("cannot create directory '\(op)': No such file or directory"); status = 1
            }
        }
        return status
    }
}

struct RmCommand: ShellCommand {
    let name = "rm"
    let summary = "remove files or directories"
    let usage = "rm [-r] [-f] path..."
    func run(_ io: CommandInvocation) -> Int32 {
        let (flags, operands) = io.parseFlags()
        let recursive = flags.contains("r") || flags.contains("R")
        let force = flags.contains("f")
        guard !operands.isEmpty else {
            if force { return 0 }
            io.error("missing operand"); return 1
        }
        var status: Int32 = 0
        for op in operands {
            let url = io.resolve(op)
            if url.path == io.shell.home.path || url.path == "/" || op == "." || op == ".." {
                io.error("refusing to remove '\(op)'"); status = 1; continue
            }
            guard io.shell.exists(url) else {
                if !force { io.error("cannot remove '\(op)': No such file or directory"); status = 1 }
                continue
            }
            if io.shell.isDirectory(url) && !recursive {
                io.error("cannot remove '\(op)': Is a directory"); status = 1; continue
            }
            do { try io.shell.fileManager.removeItem(at: url) } catch {
                io.error("cannot remove '\(op)': \(error.localizedDescription)"); status = 1
            }
        }
        return status
    }
}

/// Shared logic for `cp` and `mv`: work out each source's destination.
private func transferTargets(_ io: CommandInvocation, operands: [String]) -> [(String, URL, URL)]? {
    guard operands.count >= 2 else {
        io.error(operands.isEmpty ? "missing file operand" : "missing destination file operand after '\(operands[0])'")
        return nil
    }
    let destArg = operands.last!
    let dest = io.resolve(destArg)
    let sources = operands.dropLast()
    let destIsDir = io.shell.isDirectory(dest)
    if sources.count > 1 && !destIsDir {
        io.error("target '\(destArg)' is not a directory")
        return nil
    }
    return sources.map { src in
        let srcURL = io.resolve(src)
        return (src, srcURL, destIsDir ? dest.appendingPathComponent(srcURL.lastPathComponent) : dest)
    }
}

struct CpCommand: ShellCommand {
    let name = "cp"
    let summary = "copy files and directories"
    let usage = "cp [-r] source... dest"
    func run(_ io: CommandInvocation) -> Int32 {
        let (flags, operands) = io.parseFlags()
        let recursive = flags.contains("r") || flags.contains("R") || flags.contains("a")
        guard let targets = transferTargets(io, operands: operands) else { return 1 }
        let fm = io.shell.fileManager
        var status: Int32 = 0
        for (label, src, dst) in targets {
            guard io.shell.exists(src) else {
                io.error("cannot stat '\(label)': No such file or directory"); status = 1; continue
            }
            if io.shell.isDirectory(src) && !recursive {
                io.error("-r not specified; omitting directory '\(label)'"); status = 1; continue
            }
            if src == dst || dst.path.hasPrefix(src.path + "/") {
                io.error("cannot copy '\(label)' into itself"); status = 1; continue
            }
            do {
                if io.shell.exists(dst) {
                    if io.shell.isDirectory(dst) && !io.shell.isDirectory(src) {
                        io.error("cannot overwrite directory '\(dst.lastPathComponent)' with non-directory"); status = 1; continue
                    }
                    try fm.removeItem(at: dst)
                }
                try fm.copyItem(at: src, to: dst)
            } catch {
                io.error("cannot copy '\(label)': \(error.localizedDescription)"); status = 1
            }
        }
        return status
    }
}

struct MvCommand: ShellCommand {
    let name = "mv"
    let summary = "move or rename files"
    let usage = "mv source... dest"
    func run(_ io: CommandInvocation) -> Int32 {
        let (_, operands) = io.parseFlags()
        guard let targets = transferTargets(io, operands: operands) else { return 1 }
        let fm = io.shell.fileManager
        var status: Int32 = 0
        for (label, src, dst) in targets {
            guard io.shell.exists(src) else {
                io.error("cannot stat '\(label)': No such file or directory"); status = 1; continue
            }
            if src == dst { continue }
            if dst.path.hasPrefix(src.path + "/") {
                io.error("cannot move '\(label)' to a subdirectory of itself"); status = 1; continue
            }
            do {
                if io.shell.exists(dst) {
                    if io.shell.isDirectory(dst) && !io.shell.isDirectory(src) {
                        io.error("cannot overwrite directory '\(dst.lastPathComponent)' with non-directory"); status = 1; continue
                    }
                    try fm.removeItem(at: dst)
                }
                try fm.moveItem(at: src, to: dst)
            } catch {
                io.error("cannot move '\(label)': \(error.localizedDescription)"); status = 1
            }
        }
        return status
    }
}

struct TouchCommand: ShellCommand {
    let name = "touch"
    let summary = "create files or update timestamps"
    let usage = "touch file..."
    func run(_ io: CommandInvocation) -> Int32 {
        let (_, operands) = io.parseFlags()
        guard !operands.isEmpty else { io.error("missing file operand"); return 1 }
        var status: Int32 = 0
        for op in operands {
            let url = io.resolve(op)
            if io.shell.exists(url) {
                try? io.shell.fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            } else if !io.shell.fileManager.createFile(atPath: url.path, contents: Data()) {
                io.error("cannot touch '\(op)': No such file or directory"); status = 1
            }
        }
        return status
    }
}

// MARK: - Terminal & session

struct ClearCommand: ShellCommand {
    let name = "clear"
    let summary = "clear the terminal screen"
    func run(_ io: CommandInvocation) -> Int32 {
        io.write(ANSI.clearScreen)
        return 0
    }
}

struct HelpCommand: ShellCommand {
    let name = "help"
    let summary = "list commands, or show usage: help <command>"
    let usage = "help [command]"
    func run(_ io: CommandInvocation) -> Int32 {
        if let target = io.arguments.first {
            guard let cmd = io.shell.registry.command(named: target) else {
                io.error("no help for '\(target)'"); return 1
            }
            io.print("\(cmd.name) - \(cmd.summary)")
            io.print("usage: \(cmd.usage)")
            return 0
        }
        io.print(io.isTerminal ? ANSI.bold("Tremux built-in commands") : "Tremux built-in commands")
        let commands = io.shell.registry.all
        let width = (commands.map { $0.name.count }.max() ?? 4) + 2
        for cmd in commands {
            let padded = cmd.name + String(repeating: " ", count: width - cmd.name.count)
            io.print("  " + (io.isTerminal ? ANSI.green(padded) : padded) + cmd.summary)
        }
        io.print()
        io.print("Pipes (|), redirects (> >> <), ; && || and $VAR are supported.")
        io.print("Files live in the app's Documents folder, also visible in the Files app.")
        return 0
    }
}

struct EnvCommand: ShellCommand {
    let name = "env"
    let summary = "print environment variables"
    func run(_ io: CommandInvocation) -> Int32 {
        for key in io.shell.environment.keys.sorted() { io.print("\(key)=\(io.shell.environment[key]!)") }
        return 0
    }
}

struct ExportCommand: ShellCommand {
    let name = "export"
    let summary = "set an environment variable"
    let usage = "export NAME=value..."
    func run(_ io: CommandInvocation) -> Int32 {
        if io.arguments.isEmpty { return EnvCommand().run(io) }
        for arg in io.arguments {
            guard let eq = arg.firstIndex(of: "="), eq != arg.startIndex else {
                io.error("'\(arg)': not a valid assignment"); return 1
            }
            io.shell.environment[String(arg[..<eq])] = String(arg[arg.index(after: eq)...])
        }
        return 0
    }
}

struct UnsetCommand: ShellCommand {
    let name = "unset"
    let summary = "remove an environment variable"
    let usage = "unset NAME..."
    func run(_ io: CommandInvocation) -> Int32 {
        io.arguments.forEach { io.shell.environment[$0] = nil }
        return 0
    }
}

struct HistoryCommand: ShellCommand {
    let name = "history"
    let summary = "show command history"
    func run(_ io: CommandInvocation) -> Int32 {
        for (i, line) in io.shell.history.enumerated() {
            io.print(String(format: "%5d  ", i + 1) + line)
        }
        return 0
    }
}

struct WhoamiCommand: ShellCommand {
    let name = "whoami"
    let summary = "print the user name"
    func run(_ io: CommandInvocation) -> Int32 {
        io.print(io.shell.environment["USER"] ?? "mobile")
        return 0
    }
}

struct UnameCommand: ShellCommand {
    let name = "uname"
    let summary = "print system information"
    let usage = "uname [-a]"
    func run(_ io: CommandInvocation) -> Int32 {
        if io.arguments.contains("-a") {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            #if os(iOS)
            let os = "iOS"
            #elseif os(macOS)
            let os = "macOS"
            #else
            let os = "Linux"
            #endif
            io.print("Tremux \(os) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) in-process shell")
        } else {
            io.print("Tremux")
        }
        return 0
    }
}

struct DateCommand: ShellCommand {
    let name = "date"
    let summary = "print the date and time"
    func run(_ io: CommandInvocation) -> Int32 {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d HH:mm:ss zzz yyyy"
        io.print(f.string(from: Date()))
        return 0
    }
}

struct ExitCommand: ShellCommand {
    let name = "exit"
    let summary = "end the session and start a fresh one"
    func run(_ io: CommandInvocation) -> Int32 {
        io.shell.exitRequested = true
        return Int32(io.arguments.first ?? "0") ?? 0
    }
}

struct PkgCommand: ShellCommand {
    let name = "pkg"
    let summary = "package manager (preview)"
    let usage = "pkg list-installed"
    func run(_ io: CommandInvocation) -> Int32 {
        switch io.arguments.first {
        case "list-installed", "list":
            io.shell.registry.installedPackages.forEach { io.print($0) }
            return 0
        default:
            io.print("pkg: installing packages is on the Tremux roadmap (see README).")
            io.print("Available now: pkg list-installed")
            return io.arguments.isEmpty ? 0 : 1
        }
    }
}
