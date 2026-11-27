import Foundation

/// Thin wrapper over `URLSessionWebSocketTask` for the remote-mode relay link.
/// All callbacks are delivered on the main queue.
final class RemoteClient: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    /// Called once per connection when it ends. `code` is the WebSocket close code if known.
    var onClose: ((_ code: Int?, _ reason: String?) -> Void)?

    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var closedReported = false

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }

    var isConnected: Bool { task != nil }

    func connect(to url: URL) {
        disconnect(notify: false)
        closedReported = false
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 4 * 1024 * 1024
        self.task = task
        task.resume()
        receive(on: task)
    }

    func send(_ text: String, completion: (() -> Void)? = nil) {
        guard let task else { completion?(); return }
        task.send(.string(text)) { _ in DispatchQueue.main.async { completion?() } }
    }

    func disconnect(notify: Bool = false) {
        pingTimer?.invalidate(); pingTimer = nil
        guard let task else { return }
        self.task = nil
        if !notify { closedReported = true }
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.task === task else { return }
                switch result {
                case .success(.string(let text)):
                    self.onText?(text)
                    self.receive(on: task)
                case .success(.data(let data)):
                    if let text = String(data: data, encoding: .utf8) { self.onText?(text) }
                    self.receive(on: task)
                case .success:
                    self.receive(on: task)
                case .failure(let error):
                    let code = task.closeCode == .invalid ? nil : task.closeCode.rawValue
                    self.finish(task, code: code, reason: error.localizedDescription)
                }
            }
        }
    }

    private func finish(_ task: URLSessionWebSocketTask, code: Int?, reason: String?) {
        guard self.task === task else { return }
        self.task = nil
        pingTimer?.invalidate(); pingTimer = nil
        if closedReported { return }
        closedReported = true
        onClose?(code, reason)
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === task else { return }
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            guard let self, let task = self.task else { return }
            task.sendPing { error in
                if error != nil { DispatchQueue.main.async { self.finish(task, code: nil, reason: "ping failed") } }
            }
        }
        onOpen?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) }
        finish(webSocketTask, code: closeCode.rawValue, reason: text)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let ws = task as? URLSessionWebSocketTask else { return }
        finish(ws, code: nil, reason: error?.localizedDescription ?? "connection closed")
    }
}
