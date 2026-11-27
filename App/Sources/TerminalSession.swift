import SwiftTerm
import TremuxCore
import UIKit

/// Glue between SwiftTerm (rendering, keyboard, scrollback) and TremuxCore
/// (line editing and the in-process shell).
///
/// There is no pty and no child process: keystrokes arrive in
/// `send(source:data:)`, go through `LineEditor`, and completed lines are run
/// by `Shell` on the main thread. Output is written back with `feed`.
final class TerminalSession: NSObject, ObservableObject, TerminalViewDelegate, RemoteHost {
    let terminalView: TerminalView
    private(set) var shell: Shell
    private let editor = LineEditor()

    // Remote mode state (see Remote.swift in TremuxCore).
    @Published private(set) var remote = RemoteStatus()
    private let remoteClient = RemoteClient()
    private var reconnectAttempts = 0
    private var reconnectWork: DispatchWorkItem?
    private var runningRemoteCommand = false
    private var stopAfterCurrentRemoteCommand = false

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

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
        shell.remoteHost = self
        configureRemoteClient()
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
            let cols = terminalView.getTerminal().cols, rows = terminalView.getTerminal().rows
            shell = Shell(home: Self.homeDirectory)
            shell.remoteHost = self
            editor.reset()
            writeRaw(ANSI.clearScreen)
            updateSize(cols: cols, rows: rows)
            greet()
            return
        }
        showPrompt()
    }

    // MARK: - Remote mode

    private func configureRemoteClient() {
        remoteClient.onOpen = { [weak self] in
            guard let self, self.remote.isActive else { return }
            self.reconnectAttempts = 0
            self.setPhase(.waiting)
            self.notice("connected to relay; waiting for the controller (code \(self.remote.code ?? "?"))")
        }
        remoteClient.onText = { [weak self] text in self?.handleRemoteText(text) }
        remoteClient.onClose = { [weak self] code, reason in
            guard let self, self.remote.isActive else { return }
            if code == 4409 {
                self.stopRemote(message: "pairing code already in use; run `remote on` for a new one")
                return
            }
            self.scheduleReconnect(reason: reason)
        }
    }

    func startRemote(code: String, relay: URL) {
        reconnectWork?.cancel()
        reconnectAttempts = 0
        remote = RemoteStatus(phase: .connecting, code: code, relay: relay)
        UIApplication.shared.isIdleTimerDisabled = true // keep the screen on while remote is active
        remoteClient.connect(to: RemoteDefaults.phoneURL(relay: relay, code: code))
    }

    func stopRemote() {
        if runningRemoteCommand {
            // `remote off` sent by the controller: reply first, then disconnect.
            stopAfterCurrentRemoteCommand = true
            remote.phase = .off
            return
        }
        reconnectWork?.cancel()
        remoteClient.disconnect()
        remote = RemoteStatus()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Stop from the banner button (prints a line so the terminal shows it).
    func stopRemoteFromBanner() {
        guard remote.isActive else { return }
        stopRemote()
        writeRaw("\r" + ANSI.eraseToEOL)
        notice("remote control turned off")
        showPrompt()
        writeRaw(editor.line + ANSI.cursorLeft(editor.buffer.count - editor.cursor))
    }

    var remoteStatus: RemoteStatus { remote }

    private func stopRemote(message: String) {
        stopRemote()
        writeRaw("\r" + ANSI.eraseToEOL)
        notice(message)
        showPrompt()
        writeRaw(editor.line + ANSI.cursorLeft(editor.buffer.count - editor.cursor))
    }

    private func setPhase(_ phase: RemotePhase) {
        guard remote.isActive else { return }
        remote.phase = phase
    }

    private func scheduleReconnect(reason: String?) {
        setPhase(.reconnecting)
        reconnectAttempts += 1
        let delay = min(30.0, pow(2.0, Double(min(reconnectAttempts, 5))))
        if reconnectAttempts == 1 || reconnectAttempts % 5 == 0 {
            notice("relay connection lost (\(reason ?? "unknown")); retrying in \(Int(delay))s")
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.remote.isActive, let code = self.remote.code, let relay = self.remote.relay else { return }
            self.remote.phase = .connecting
            self.remoteClient.connect(to: RemoteDefaults.phoneURL(relay: relay, code: code))
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Print a remote-mode status line without disturbing the line being typed.
    private func notice(_ text: String) {
        writeRaw("\r" + ANSI.eraseToEOL)
        write(ANSI.magenta("[remote] ") + text + "\n")
        if !runningRemoteCommand {
            writeRaw(editor.prompt + editor.line + ANSI.cursorLeft(editor.buffer.count - editor.cursor))
        }
    }

    private func handleRemoteText(_ text: String) {
        // Only act while the user has remote mode switched on.
        guard remote.isActive else { return }
        let actions = RemoteProtocol.handle(text, version: Self.appVersion, cwd: shell.displayPath(shell.cwd))
        for action in actions {
            switch action {
            case .phase(let p): setPhase(p)
            case .send(let message): remoteClient.send(message.encoded())
            case .notice(let line): notice(line)
            case .stop(let reason): stopRemote(message: reason)
            case .run(let id, let command): runRemote(id: id, command: command)
            }
        }
    }

    /// Run a controller's command exactly as if it had been typed, visibly.
    private func runRemote(id: String, command: String) {
        guard remote.phase == .paired || remote.phase == .waiting else {
            remoteClient.send(RemoteMessage.error(id: id, message: "remote mode is not active").encoded())
            return
        }
        runningRemoteCommand = true
        // Replace whatever is on the input line with the remote command, echoed after the prompt.
        writeRaw("\r" + ANSI.eraseToEOL + ANSI.magenta("[remote] ") + shell.prompt + command + "\r\n")
        let (result, reply) = RemoteProtocol.execute(id: id, command: command, in: shell)
        write(result.output)
        if !result.output.isEmpty && !result.output.hasSuffix("\n") && !result.output.hasSuffix(ANSI.clearScreen) {
            writeRaw("\r\n")
        }
        runningRemoteCommand = false

        let finishStop = stopAfterCurrentRemoteCommand
        remoteClient.send(reply.encoded()) { [weak self] in
            guard let self, finishStop else { return }
            self.stopAfterCurrentRemoteCommand = false
            self.reconnectWork?.cancel()
            self.remoteClient.disconnect()
            self.remote = RemoteStatus()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        if finishStop { remote = RemoteStatus(phase: .off) }

        if result.exitRequested {
            let cols = terminalView.getTerminal().cols, rows = terminalView.getTerminal().rows
            shell = Shell(home: Self.homeDirectory)
            shell.remoteHost = self
            updateSize(cols: cols, rows: rows)
        }
        showPrompt()
        writeRaw(editor.line + ANSI.cursorLeft(editor.buffer.count - editor.cursor))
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
