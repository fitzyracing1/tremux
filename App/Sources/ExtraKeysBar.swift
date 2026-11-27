import UIKit

/// Termux-style two-row extra keys shown above the software keyboard.
///
///     ESC  /   -   |  HOME  ↑  END  PGUP
///     TAB CTRL ~   >   ←    ↓   →   PGDN
final class ExtraKeysBar: UIInputView {
    enum Key: Equatable {
        case esc, ctrl, tab, up, down, left, right, home, end, pageUp, pageDown
        case text(String)

        var label: String {
            switch self {
            case .esc: return "ESC"
            case .ctrl: return "CTRL"
            case .tab: return "TAB"
            case .up: return "↑"
            case .down: return "↓"
            case .left: return "←"
            case .right: return "→"
            case .home: return "HOME"
            case .end: return "END"
            case .pageUp: return "PGUP"
            case .pageDown: return "PGDN"
            case .text(let s): return s
            }
        }

        /// Bytes this key sends to the line editor (nil for modifier/scroll keys).
        var bytes: [UInt8]? {
            switch self {
            case .esc: return [0x1b]
            case .tab: return [0x09]
            case .up: return Array("\u{1b}[A".utf8)
            case .down: return Array("\u{1b}[B".utf8)
            case .right: return Array("\u{1b}[C".utf8)
            case .left: return Array("\u{1b}[D".utf8)
            case .home: return Array("\u{1b}[H".utf8)
            case .end: return Array("\u{1b}[F".utf8)
            case .text(let s): return Array(s.utf8)
            case .ctrl, .pageUp, .pageDown: return nil
            }
        }
    }

    static let rows: [[Key]] = [
        [.esc, .text("/"), .text("-"), .text("|"), .home, .up, .end, .pageUp],
        [.tab, .ctrl, .text("~"), .text(">"), .left, .down, .right, .pageDown],
    ]

    private weak var session: TerminalSession?
    private var ctrlButton: UIButton?

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 84), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth]
        allowsSelfSizing = true
        backgroundColor = UIColor(white: 0.08, alpha: 1)
        buildRows()
        session.onCtrlChanged = { [weak self] armed in self?.updateCtrl(armed) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 84) }

    private func buildRows() {
        let column = UIStackView()
        column.axis = .vertical
        column.distribution = .fillEqually
        column.spacing = 2
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        for row in Self.rows {
            let stack = UIStackView()
            stack.axis = .horizontal
            stack.distribution = .fillEqually
            stack.spacing = 2
            for key in row { stack.addArrangedSubview(makeButton(key)) }
            column.addArrangedSubview(stack)
        }
    }

    private func makeButton(_ key: Key) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(key.label, for: .normal)
        button.titleLabel?.font = UIFont.monospacedSystemFont(ofSize: key.label.count > 2 ? 13 : 17, weight: .medium)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = UIColor(white: 0.16, alpha: 1)
        button.layer.cornerRadius = 5
        button.accessibilityLabel = key.label
        button.addAction(UIAction { [weak self] _ in self?.tapped(key) }, for: .touchUpInside)
        if key == .ctrl { ctrlButton = button }
        return button
    }

    private func tapped(_ key: Key) {
        guard let session else { return }
        UIDevice.current.playInputClick()
        switch key {
        case .ctrl: session.ctrlArmed.toggle()
        case .pageUp: session.pageUp()
        case .pageDown: session.pageDown()
        default: if let bytes = key.bytes { session.handleInput(bytes) }
        }
    }

    private func updateCtrl(_ armed: Bool) {
        ctrlButton?.backgroundColor = armed ? UIColor(red: 0.2, green: 0.55, blue: 0.3, alpha: 1) : UIColor(white: 0.16, alpha: 1)
    }
}

extension ExtraKeysBar: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
