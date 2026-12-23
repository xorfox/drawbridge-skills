import SwiftUI

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(subviews: subviews, in: proposal.replacingUnspecifiedDimensions().width).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(subviews: subviews, in: bounds.width)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }
    private func layout(subviews: Subviews, in width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for sub in subviews {
            let s = sub.sizeThatFits(.unspecified)
            if x + s.width > width && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
            rowH = max(rowH, s.height); x += s.width + spacing
        }
        return (CGSize(width: width, height: y + rowH), frames)
    }
}

struct ContentView: View {
    @StateObject private var auth = AuthManager()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusRow
            buttonRow
            logView
        }
        .padding()
#if os(macOS)
        .frame(minWidth: 750, minHeight: 450)
#endif
    }

    private var statusRow: some View {
        HStack {
            if auth.isSignedIn {
                Text("Signed in as: \(auth.userEmail ?? "unknown")")
                    .foregroundColor(.green)
            } else {
                Text("Not signed in")
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .font(.headline)
    }

    private var buttonRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            buttonGrid([
                ("Sign In",          { Task { await auth.signIn() } }),
                ("Sign In (E)",      { Task { await auth.signIn(ephemeral: true) } }),
                ("Refresh",          { Task { await auth.refresh() } }),
                ("Log Out",          { Task { await auth.logout() } }),
                ("Clear Locally",    { auth.clearTokensLocally() }),
            ])
            buttonGrid([
                ("Tampered PKCE",    { Task { await auth.testTamperedPKCE() } }),
                ("Logout+Test RT",   { Task { await auth.logoutAndTestSavedToken() } }),
                ("Save RT+Refresh",  { Task { await auth.saveOldTokenAndRefresh() } }),
                ("Replay Prev RT",   { Task { await auth.replayOldToken() } }),
                ("Revoke Token",     { Task { await auth.revokeToken() } }),
            ])
            FlowLayout(spacing: 6) {
                Button("Sign In Offline",  action: { Task { await auth.signInOffline() } }).buttonStyle(.bordered)
                Button("Reg Passkey",      action: { Task { await auth.signInPasskey() } }).buttonStyle(.bordered)
                Button("Save Session A",   action: { auth.saveCurrentAsSessionA() }).buttonStyle(.bordered)
                Button("Replay Session A", action: { Task { await auth.replaySessionAToken() } }).buttonStyle(.bordered)
#if os(macOS)
                Button("Sign In Loopback", action: { Task { await auth.signInLoopback() } }).buttonStyle(.bordered)
#endif
            }
            Toggle("Tamper next exchange", isOn: $auth.tamperNextExchange)
#if os(macOS)
                .toggleStyle(.checkbox)
#endif
        }
    }

    private func buttonGrid(_ items: [(String, () -> Void)]) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.0) { label, action in
                Button(label, action: action)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var logView: some View {
        Group {
            Text("Log").font(.caption.bold())
            ScrollViewReader { proxy in
                ScrollView {
                    Text(auth.logLines.joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .id("log")
                }
                .onChange(of: auth.logLines.count) { _ in
                    proxy.scrollTo("log", anchor: .bottom)
                }
            }
#if os(macOS)
            .background(Color(NSColor.textBackgroundColor))
#else
            .background(Color(UIColor.secondarySystemBackground))
#endif
            .cornerRadius(6)
        }
    }
}
