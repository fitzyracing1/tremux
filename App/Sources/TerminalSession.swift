import SwiftTerm
import TremuxCore
import UIKit

/// Glue between SwiftTerm (rendering, keyboard, scrollback) and TremuxCore
/// (line editing and the in-process shell).
///
/// There is no pty and no child process: keystrokes arrive in
/// `send(source:data:)`, go through `LineEditor`, and completed lines are run
/// by `Shell` on the main thread. Output is written back with `feed`.
final class TerminalSession: NSObject, ObservableObject, TerminalViewDelegate {
    let terminalView: TerminalView
    private(set) var shell: Shell
    private let editor = LineEditor()

    /// Sticky Ctrl from the extra-keys row: applies to the next key, then clears.
    var ctrlArmed = false {
        didSet { onCtrlChanged?(ctrlArmed) }
    }
    var onCtrlChanged: ((Bool) -> Void)?

    static var homeDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    override init() {
        terminalView = TerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        shell = Shell(home: Self.homeDirectory)
        super.init()
        configureView()
        configureEditor()
        greet()
    }

    private func configureView() {
        terminalView.terminalDelegate = self
        terminalView.changeScrollback(10_000)
        terminalView.font = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        terminalView.nativeBackgroundColor = .black
        terminalView.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        terminalView.caretColor = UIColor(red: 0.3, green: 0.9, blue: 0.45, alpha: 1)
        terminalView.keyboardAppearance = .dark
        terminalView.inputAccessoryView = ExtraKeysBar(session: self)
    }

    private func configureEditor() {
        editor.historyProvider = { [weak self] in self?.shell.history ?? [] }
        editor.completionProvider = { [weak self] text in
            self?.shell.completions(for: text) ?? (word: "", candidates: [])
        }
    }

    private func greet() {
        let motd = """
        Welcome to \(ANSI.boldGreen("Tremux"))!

        A Termux-inspired terminal for iPhone. Commands run in-process inside
        the app sandbox; your home (~) is the app's Documents folder, which is
        also visible in the Files app.

          \(ANSI.green("help"))   list the available commands
          \(ANSI.green("pkg"))    package manager (preview)

        Report issues: https://github.com/fitzyracing1/tremux/issues


        """
        write(motd)
        showPrompt()
    }

    // MARK: - Output

    /// Write shell output (`\n` line endings) to the terminal.
    private func write(_ text: String) {
        guard !text.isEmpty else { return }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        terminalView.feed(text: normalized)
    }

    /// Write bytes produced by the line editor (already terminal-ready).
    private func writeRaw(_ text: String) {
        guard !text.isEmpty else { return }
        terminalView.feed(text: text)
    }

    private func showPrompt() {
        editor.prompt = shell.prompt
        writeRaw(shell.prompt)
    }

    // MARK: - Input

    /// Entry point for every keystroke: the system keyboard (via SwiftTerm)
    /// and the extra-keys row both end up here.
    func handleInput(_ input: [UInt8]) {
        var bytes = input
        if ctrlArmed {
            bytes = ControlKey.apply(to: bytes)
            ctrlArmed = false
        }
        for event in editor.feed(bytes) {
            switch event {
            case .output(let text):
                writeRaw(text)
            case .submit(let line):
                run(line)
            case .interrupt:
                showPrompt()
            case .clearScreen:
                writeRaw(ANSI.clearScreen)
                showPrompt()
                writeRaw(editor.line + ANSI.cursorLeft(editor.buffer.count - editor.cursor))
            case .endOfInput:
                writeRaw("\u{7}")
            }
        }
    }

    private func run(_ line: String) {
        let result = shell.execute(line)
        write(result.output)
        if !result.output.isEmpty && !result.output.hasSuffix("\n") && !result.output.hasSuffix(ANSI.clearScreen) {
            writeRaw("\r\n")
        }
        if result.exitRequested {
            // There is no parent process to return to: start a fresh session.
            shell = Shell(home: Self.homeDirectory)
            editor.reset()
            writeRaw(ANSI.clearScreen)
            updateSize(cols: terminalView.getTerminal().cols, rows: terminalView.getTerminal().rows)
            greet()
            return
        }
        showPrompt()
    }

    func pageUp() { terminalView.pageUp() }
    func pageDown() { terminalView.pageDown() }

    private func updateSize(cols: Int, rows: Int) {
        shell.environment["COLUMNS"] = String(cols)
        shell.environment["LINES"] = String(rows)
    }

    // MARK: - TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        handleInput(Array(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        updateSize(cols: newCols, rows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            UIApplication.shared.open(url)
        }
    }

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) {
            UIPasteboard.general.string = text
        }
    }
}
