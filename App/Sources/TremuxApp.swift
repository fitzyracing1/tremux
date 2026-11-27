import SwiftUI
import TremuxCore

@main
struct TremuxApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var session = TerminalSession()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                if session.remote.isActive {
                    RemoteBanner(status: session.remote) { session.stopRemoteFromBanner() }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                TerminalScreen(session: session)
                    .padding(.horizontal, 2)
            }
            .animation(.easeInOut(duration: 0.2), value: session.remote.isActive)
        }
        .preferredColorScheme(.dark)
    }
}

/// Hosts SwiftTerm's UIKit `TerminalView` inside SwiftUI.
struct TerminalScreen: UIViewRepresentable {
    let session: TerminalSession

    func makeUIView(context: Context) -> UIView {
        let view = session.terminalView
        DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Always-visible indicator while remote control is on.
struct RemoteBanner: View {
    let status: RemoteStatus
    let stop: () -> Void

    private var color: Color {
        switch status.phase {
        case .paired: return Color(red: 0.85, green: 0.25, blue: 0.2)
        case .reconnecting: return Color(red: 0.55, green: 0.45, blue: 0.1)
        default: return Color(red: 0.8, green: 0.45, blue: 0.1)
        }
    }

    private var detail: String {
        switch status.phase {
        case .paired: return "controller connected"
        case .waiting: return "waiting for controller"
        case .connecting: return "connecting…"
        case .reconnecting: return "reconnecting…"
        case .off: return "off"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 14, weight: .bold))
            VStack(alignment: .leading, spacing: 1) {
                Text("REMOTE CONTROL ON")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                Text("\(status.code ?? "") · \(detail)")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
            }
            Spacer()
            Button(action: stop) {
                Text("Stop")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.22))
                    .clipShape(Capsule())
            }
            .accessibilityLabel("Stop remote control")
        }
        .foregroundColor(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color)
    }
}
