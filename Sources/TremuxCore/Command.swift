import Foundation

/// A command that Tremux can run.
///
/// This is the plug-in point for everything the shell can do. A command is a
/// plain Swift value that receives its arguments, standard input and a handle
/// on the shell, and writes to standard output / standard error. Commands run
/// in-process (iOS forbids `fork()`/`exec()` of arbitrary binaries), so a
/// command must never call `exit()` and should avoid blocking for long.
///
/// To add a command, conform to `ShellCommand` and register it:
///
/// ```swift
/// struct HelloCommand: ShellCommand {
///     let name = "hello"
///     let summary = "print a greeting"
///     func run(_ io: CommandInvocation) -> Int32 {
///         io.print("hello, \(io.arguments.first ?? "world")")
///         return 0
///     }
/// }
/// shell.registry.register(HelloCommand())
/// ```
///
/// Groups of commands can be shipped together as a `CommandPackage`
/// (see `CommandRegistry.install(_:)`); that is the seam the future package
/// manager will use.
public protocol ShellCommand {
    /// The word the user types, e.g. `ls`.
    var name: String { get }
    /// One-line description shown by `help`.
    var summary: String { get }
    /// Usage text shown by `help <name>`. Defaults to `name`.
    var usage: String { get }
    /// Run the command. Return the exit status (0 = success).
    func run(_ io: CommandInvocation) -> Int32
}

public extension ShellCommand {
    var usage: String { name }
}

/// A bundle of related commands, the unit a package manager installs.
public protocol CommandPackage {
    var packageName: String { get }
    var commands: [ShellCommand] { get }
}

/// Everything a running command can see and do.
public final class CommandInvocation {
    /// The command name as typed (argv[0]).
    public let name: String
    /// Arguments after the command name, already expanded (quotes, `$VAR`, `~`, globs).
    public let arguments: [String]
    /// Text piped or redirected into the command, or `nil` when stdin is the terminal.
    public let stdin: String?
    /// The shell running this command (cwd, environment, registry, file helpers).
    public let shell: Shell
    /// True when stdout goes straight to the terminal (not a pipe or file),
    /// so commands may use colors and column layouts.
    public let isTerminal: Bool

    public private(set) var stdout = ""
    public private(set) var stderr = ""

    public init(name: String, arguments: [String], stdin: String?, shell: Shell, isTerminal: Bool = false) {
        self.name = name
        self.arguments = arguments
        self.stdin = stdin
        self.shell = shell
        self.isTerminal = isTerminal
    }

    /// Terminal width in columns (from `$COLUMNS`, default 80).
    public var columns: Int { Int(shell.environment["COLUMNS"] ?? "") ?? 80 }

    /// Write to standard output without a trailing newline.
    public func write(_ text: String) { stdout += text }

    /// Write a line to standard output.
    public func print(_ text: String = "") { stdout += text + "\n" }

    /// Write a line to standard error, prefixed with the command name.
    public func error(_ text: String) { stderr += "\(name): \(text)\n" }

    /// Resolve a user-supplied path against the shell's working directory.
    public func resolve(_ path: String) -> URL { shell.resolve(path) }

    /// Split `arguments` into single-letter flags and operands.
    /// `-rf` becomes flags `r`,`f`; `--` ends flag parsing; a lone `-` is an operand.
    public func parseFlags() -> (flags: Set<Character>, operands: [String]) {
        var flags = Set<Character>()
        var operands: [String] = []
        var flagsDone = false
        for arg in arguments {
            if !flagsDone && arg == "--" { flagsDone = true; continue }
            if !flagsDone && arg.hasPrefix("-") && arg.count > 1 {
                for c in arg.dropFirst() { flags.insert(c) }
            } else {
                operands.append(arg)
            }
        }
        return (flags, operands)
    }
}

/// The table of commands the shell knows about.
public final class CommandRegistry {
    private var table: [String: ShellCommand] = [:]
    public private(set) var installedPackages: [String] = []

    public init() {}

    /// Register (or replace) a single command.
    public func register(_ command: ShellCommand) {
        table[command.name] = command
    }

    /// Install every command from a package.
    public func install(_ package: CommandPackage) {
        package.commands.forEach(register)
        if !installedPackages.contains(package.packageName) {
            installedPackages.append(package.packageName)
        }
    }

    public func unregister(_ name: String) { table[name] = nil }

    public func command(named name: String) -> ShellCommand? { table[name] }

    /// All command names, sorted.
    public var names: [String] { table.keys.sorted() }

    /// All commands, sorted by name.
    public var all: [ShellCommand] { names.compactMap { table[$0] } }

    /// A registry pre-loaded with the built-in core utilities.
    public static func standard() -> CommandRegistry {
        let registry = CommandRegistry()
        registry.install(CoreUtilsPackage())
        return registry
    }
}
