import SwiftUI

struct ContentView: View {
    @StateObject private var auth = DrawbridgeAuth(config: AppAuth.drawbridge)
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if auth.isSigningIn {
                ProgressView("Signing in…")
            } else if auth.isSignedIn {
                signedInView
            } else {
                signedOutView
            }
            if let message {
                Text(message)
            }
        }
        .padding()
    }

    private var signedInView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(auth.email.map { "Signed in as \($0)" } ?? "Signed in")
            Button("Get access token") { Task { await getAccessToken() } }
            Button("Sign out") { Task { await auth.signOut() } }
        }
    }

    private var signedOutView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Not signed in")
            Button("Sign in") { Task { await signIn() } }
        }
    }

    private func signIn() async {
        do {
            _ = try await auth.signIn(options: SignInOptions())
            message = nil
        } catch {
            message = DrawbridgeAuth.isUserCancellation(error) ? nil : error.localizedDescription
        }
    }

    private func getAccessToken() async {
        do {
            // This is the call every authenticated request starts with.
            _ = try await auth.validAccessToken()
            message = "Access token valid until \(Self.timeString(auth.tokens?.expiresAt))"
        } catch {
            message = error.localizedDescription
        }
    }

    private static func timeString(_ date: Date?) -> String {
        guard let date else { return "an unknown time" }
        return DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .medium)
    }
}
