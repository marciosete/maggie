import MaggieRemote
import SwiftUI

/// Where the device should bring a session it opens.
enum OpenSessionsIn: String, CaseIterable, Identifiable {
    case device
    case deviceAndMac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .device: return "This device"
        case .deviceAndMac: return "This device and the Mac"
        }
    }
}

/// A session: its header, and its terminal.
struct SessionDetailView: View {
    @EnvironmentObject private var client: RemoteClient
    let session: SidebarSession
    @Binding var selection: String?
    @AppStorage("OpenSessionsIn") private var openIn = OpenSessionsIn.device
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var confirmingClose = false
    @State private var splitID: String?
    @State private var choosingSplit = false

    var body: some View {
        // The terminal takes all the room; the session's light rides in the title, and
        // its model and branch are in the sidebar.
        HStack(spacing: 0) {
            TerminalPane(id: session.id, client: client)
            if let splitID, let other = client.sidebar?.session(id: splitID) {
                Divider()
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        SessionTitle(session: other)
                        Spacer()
                        Button {
                            self.splitID = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close Split")
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    Divider()
                    TerminalPane(id: other.id, client: client)
                }
                .id(other.id)
            }
        }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                SessionTitle(session: session)
            }
        }
        .sheet(isPresented: $choosingSplit) {
            SessionPicker(excluding: session.id) { splitID = $0 }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if sizeClass == .regular {
                    Button {
                        choosingSplit = true
                    } label: {
                        Label("Open Beside", systemImage: "rectangle.split.2x1")
                    }
                }
                Button {
                    client.send(.focusSession(SessionRef(id: session.id)))
                } label: {
                    Label("Show on Mac", systemImage: "macbook")
                }
                Button(role: .destructive) {
                    close(force: false)
                } label: {
                    Label("Close Session", systemImage: "xmark.circle")
                }
            }
        }
        .confirmationDialog("Close this session?", isPresented: $confirmingClose, titleVisibility: .visible) {
            Button("Close Session", role: .destructive) { close(force: true) }
        } message: {
            Text("A process is still running in it. Closing ends it, as on the Mac.")
        }
        .onAppear {
            if openIn == .deviceAndMac { client.send(.focusSession(SessionRef(id: session.id))) }
        }
    }

    private func close(force: Bool) {
        let id = session.id
        Task {
            let reason: SessionClosed.Reason? = await client.request(.closeSession(CloseSession(id: id, force: force))) { message in
                if case .sessionClosed(let closed) = message, closed.id == id { return closed.reason }
                return nil
            }
            switch reason {
            case .processRunning: confirmingClose = true
            case .closed, .notFound: selection = nil
            default: break
            }
        }
    }
}

/// One session's terminal, mirrored while shown.
struct TerminalPane: View {
    @StateObject private var terminal: TerminalSession
    @AppStorage("TerminalFontSize") private var fontSize = 13.0

    init(id: String, client: RemoteClient) {
        _terminal = StateObject(wrappedValue: TerminalSession(id: id, client: client))
    }

    var body: some View {
        ZStack {
            TerminalViewRepresentable(session: terminal, fontSize: fontSize)
            switch terminal.state {
            case .opening:
                ProgressView("Opening…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            case .closed(let reason):
                ContentUnavailableView("Session Ended", systemImage: "terminal", description: Text(Self.describe(reason)))
                    .background(.background)
            case .live:
                EmptyView()
            }
        }
        .onAppear { terminal.resume() }
        .onDisappear { terminal.leave() }
    }

    private static func describe(_ reason: SessionClosed.Reason) -> String {
        switch reason {
        case .closed: return "The session was closed on the Mac."
        case .notFound: return "The Mac no longer has this session."
        case .processRunning, .left, .overflow: return "The session isn't mirrored."
        }
    }
}

/// Picks a session to open beside the current one.
struct SessionPicker: View {
    @EnvironmentObject private var client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    let excluding: String
    var picked: (String) -> Void

    var body: some View {
        NavigationStack {
            List(client.sidebar?.sessions.filter { $0.id != excluding } ?? []) { session in
                Button {
                    picked(session.id)
                    dismiss()
                } label: {
                    SessionRow(session: session)
                }
                .foregroundStyle(.primary)
            }
            .navigationTitle("Open Beside")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// A session's light and title on one line, for the navigation bar.
struct SessionTitle: View {
    let session: SidebarSession

    var body: some View {
        HStack(spacing: 6) {
            LightDot(light: session.light)
            Text(session.title)
                .font(.headline)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([session.title, session.lightLabel].compactMap { $0 }.joined(separator: ", "))
    }
}

