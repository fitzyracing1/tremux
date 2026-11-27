import SwiftUI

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
            TerminalScreen(session: session)
                .padding(.horizontal, 2)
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
