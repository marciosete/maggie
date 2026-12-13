import MaggieRemote
import SwiftUI

@main
struct MaggieMobileApp: App {
    @UIApplicationDelegateAdaptor private var push: PushNotifications
    @StateObject private var hosts = HostStore()
    @StateObject private var client = RemoteClient()
    @StateObject private var voice = VoiceHandset()
    @State private var invitation: InvitationItem?
    @State private var background = BackgroundGrace()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(hosts)
                .environmentObject(client)
                .environmentObject(push)
                .environmentObject(voice)
                .onAppear { voice.attach(to: client) }
                .onOpenURL { url in
                    if let found = PairingInvitation(url: url) { invitation = InvitationItem(invitation: found) }
                }
                .sheet(item: $invitation) { item in
                    PairingView(invitation: item.invitation)
                        .environmentObject(hosts)
                        .environmentObject(client)
                        .environmentObject(push)
                }
                .onReceive(push.$token) { client.pushToken = $0 }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        // As the voice's handset the app records on, and iOS keeps it
                        // running; the connection carries the audio and stays.
                        if !voice.capturing { background.begin { client.suspend() } }
                    case .active:
                        // Coming back, reconnect at once rather than waiting out the backoff.
                        background.end()
                        client.resume()
                    default:
                        break
                    }
                }
        }
    }
}

/// Keeps the connection for the time iOS grants an app going to the background, so a
/// quick switch away and back loses nothing, then lets it go.
@MainActor
final class BackgroundGrace {
    private var task: UIBackgroundTaskIdentifier = .invalid
    private var timer: Timer?

    /// How long to hold on, within what iOS usually allows.
    static let grace: TimeInterval = 25

    func begin(expired: @escaping () -> Void) {
        end()
        let finish = { [weak self] in
            expired()
            self?.end()
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Maggie connection") {
            MainActor.assumeIsolated { finish() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.grace, repeats: false) { _ in
            MainActor.assumeIsolated { finish() }
        }
    }

    func end() {
        timer?.invalidate()
        timer = nil
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }
}

/// A pairing link opened from outside the app.
struct InvitationItem: Identifiable {
    let invitation: PairingInvitation
    var id: String { invitation.url.absoluteString }
}

/// Pairing until there is a Mac, then the sidebar and sessions.
struct RootView: View {
    @EnvironmentObject private var hosts: HostStore
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        Group {
            if hosts.hosts.isEmpty {
                WelcomeView()
            } else {
                ContentView()
            }
        }
        .onAppear(perform: connectToSelected)
        .onChange(of: hosts.selected) { _, _ in connectToSelected() }
    }

    private func connectToSelected() {
        guard let host = hosts.selected else {
            client.disconnect()
            return
        }
        if client.host != host { client.connect(to: host) }
    }
}

struct WelcomeView: View {
    @State private var pairing = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Maggie on the go")
                .font(.title.bold())
            Text("Pair with Maggie on your Mac to see its sessions and steer them from here. On the Mac, open Settings › Mobile and choose Pair a Device.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Button("Pair a Mac") { pairing = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding()
        .sheet(isPresented: $pairing) { PairingView(invitation: nil) }
    }
}
