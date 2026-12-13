import MaggieRemote
import SwiftUI

/// The sidebar beside the session on iPad, the list that pushes it on iPhone.
struct ContentView: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var push: PushNotifications
    @EnvironmentObject private var hosts: HostStore
    @State private var selection: String?
    @State private var visibility: NavigationSplitViewVisibility = .all

    var body: some View {
        split
            .onReceive(push.$requestedSession) { requested in
                // A notification was tapped: open its session.
                guard let requested else { return }
                hosts.reveal(requested, in: client.sidebar)
                selection = requested
                push.requestedSession = nil
            }
    }

    private var split: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            SidebarView(selection: $selection)
        } detail: {
            if let id = selection, let session = client.sidebar?.session(id: id) {
                SessionDetailView(session: session, selection: $selection)
                    .id(id)
            } else {
                ContentUnavailableView("No Session", systemImage: "terminal", description: Text("Pick a session in the sidebar, or start one in a folder."))
            }
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var hosts: HostStore
    @Binding var selection: String?
    @State private var query = ""
    @State private var expanded: [String: Bool] = [:]
    @State private var newSession = false
    @State private var settings = false
    @State private var showingBoard = false
    @State private var showingUsage = false
    @State private var showingVoice = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Sessions waiting for an answer, for the quick replies on iPhone.
    private var waiting: [SidebarSession] {
        client.sidebar?.sessions(in: hosts.windowID).filter { $0.light == .waiting } ?? []
    }

    /// The window shown, while the Mac still has it.
    private var window: SidebarWindow? {
        client.sidebar?.shownWindow(hosts.windowID)
    }

    var body: some View {
        List(selection: $selection) {
            if let mismatch = client.versionMismatch {
                Section {
                    Label(
                        mismatch == .updateMac ? "Update Maggie on your Mac to use everything here." : "Update Maggie on this device to use everything the Mac offers.",
                        systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout)
                }
            }
            if let windows = client.sidebar?.windows, windows.count > 1 {
                Section {
                    WindowPicker(windows: windows, shown: window?.id)
                }
            }
            if sizeClass == .compact, !waiting.isEmpty, query.isEmpty {
                Section("Waiting for You") {
                    ForEach(waiting) { session in
                        QuickReplyRow(session: session)
                    }
                }
            }
            Section {
                if let snapshot = client.sidebar {
                    ForEach(SidebarNode.nodes(for: snapshot, window: window?.id, query: query)) { node in
                        SidebarNodeView(node: node, expanded: $expanded)
                    }
                }
            } header: {
                ConnectionHeader()
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $query, prompt: "Search sessions")
        .navigationTitle(window?.title ?? hosts.selected?.name ?? "Maggie")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newSession = true
                } label: {
                    Label("New Session", systemImage: "plus")
                        .accessibilityIdentifier("new-session")
                }
                .disabled(client.sidebar == nil)
            }
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    settings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    showingBoard = true
                } label: {
                    Label("Board", systemImage: "rectangle.split.3x1")
                }
                .disabled(!client.isConnected)
                Spacer()
                if client.capabilities.contains(RemoteCapability.voice) {
                    VoiceButton(showing: $showingVoice)
                    Spacer()
                }
                Button {
                    showingUsage = true
                } label: {
                    Label("Usage", systemImage: "chart.line.uptrend.xyaxis")
                }
                .disabled(!client.isConnected)
            }
        }
        .sheet(isPresented: $newSession) {
            NewSessionSheet(window: window) { created in selection = created }
        }
        .sheet(isPresented: $settings) {
            SettingsView()
        }
        .fullScreenCover(isPresented: $showingBoard) {
            BoardView { id in
                hosts.reveal(id, in: client.sidebar)
                selection = id
            }
        }
        .sheet(isPresented: $showingUsage) {
            UsageView()
        }
        .sheet(isPresented: $showingVoice) {
            VoiceView()
                .presentationDetents([.medium, .large])
        }
    }
}

/// Which of the Mac's windows the sidebar shows, each by its name, or all of them. A
/// window's symbol is its light that needs attention most.
struct WindowPicker: View {
    @EnvironmentObject private var hosts: HostStore
    let windows: [SidebarWindow]
    let shown: String?

    var body: some View {
        Picker(selection: Binding(get: { shown }, set: { hosts.showWindow($0) })) {
            Label("All Windows", systemImage: "macwindow.on.rectangle")
                .tag(String?.none)
            ForEach(windows) { window in
                Label(window.title, systemImage: SessionLight.mostUrgent(window.sessions.compactMap(\.light))?.symbolName ?? "macwindow")
                    .tag(Optional(window.id))
            }
        } label: {
            Label("Window", systemImage: "macwindow")
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("window-picker")
    }
}

/// A waiting session with the replies an agent most often wants, on iPhone.
struct QuickReplyRow: View {
    @EnvironmentObject private var client: RemoteClient
    let session: SidebarSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            HStack {
                ForEach(["yes", "continue", "y"], id: \.self) { reply in
                    Button(reply) {
                        QuickReply.send(reply + "\r", to: session.id, client: client)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Reply \(reply) to \(session.title)")
                }
            }
        }
    }
}

/// What a session row's menu offers: as the Mac's sidebar, and a look at its screen.
struct SessionActions: ViewModifier {
    @EnvironmentObject private var client: RemoteClient
    let session: SidebarSession
    @State private var renaming = false
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button {
                    client.send(.focusSession(SessionRef(id: session.id)))
                } label: {
                    Label("Show on Mac", systemImage: "macbook")
                }
                Button {
                    title = session.title
                    renaming = true
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    client.send(.closeSession(CloseSession(id: session.id, force: true)))
                } label: {
                    Label("Close Session", systemImage: "xmark.circle")
                }
            } preview: {
                SessionPeekView(id: session.id)
                    .environmentObject(client)
            }
            .alert("Rename Session", isPresented: $renaming) {
                TextField("Title", text: $title)
                Button("Rename") { client.send(.renameSession(RenameSession(id: session.id, title: title))) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("An empty title goes back to the one the terminal sets.")
            }
    }
}

/// A row, or a group, folder or folder group with its rows inside.
struct SidebarNodeView: View {
    let node: SidebarNode
    @Binding var expanded: [String: Bool]

    var body: some View {
        if let session = node.session {
            SessionRow(session: session)
                .tag(session.id)
                .modifier(SessionActions(session: session))
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded[node.id] ?? node.expanded },
                set: { expanded[node.id] = $0 }
            )) {
                ForEach(node.children ?? []) { child in
                    AnyView(SidebarNodeView(node: child, expanded: $expanded))
                }
            } label: {
                ContainerLabel(node: node)
            }
        }
    }
}

struct ContainerLabel: View {
    let node: SidebarNode

    var body: some View {
        HStack(spacing: 8) {
            switch node.kind {
            case .group(let group):
                Image(systemName: "square.stack")
                    .foregroundStyle(group.color?.color ?? .secondary)
                Text(group.name)
            case .folder(let folder):
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(folder.name)
                    Text(folder.abbreviatedPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .folderGroup(let group):
                Image(systemName: "folder.badge.gearshape")
                    .foregroundStyle(.secondary)
                Text(group.name)
            case .session:
                EmptyView()
            }
            Spacer()
            if let light = node.light {
                Circle()
                    .fill(light.color.color)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel(light.label)
            }
        }
        .font(.subheadline.weight(.semibold))
    }
}

/// A session as the Mac's sidebar shows it: its light, title, what it is doing and since
/// when, and which agent, model and branch.
struct SessionRow: View {
    let session: SidebarSession

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            LightDot(light: session.light)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title.isEmpty ? "Terminal" : session.title)
                    .fontWeight(session.finishedUnseen ? .semibold : .regular)
                    .lineLimit(1)
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if session.bell {
                Image(systemName: "bell.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Bell")
            }
            if session.finishedUnseen {
                Circle().frame(width: 6, height: 6).accessibilityLabel("Finished while you were away")
            }
            StatusText(session: session)
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        var parts: [String] = []
        if let agent = session.agent { parts.append(agent.displayName) }
        if let model = session.model { parts.append(model) }
        if let branch = session.branch { parts.append(session.isWorktree ? "⑂ \(branch)" : branch) }
        return parts.joined(separator: " · ")
    }
}

struct LightDot: View {
    let light: SessionLight?

    var body: some View {
        Group {
            if let light {
                Image(systemName: light.symbolName)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(light.color.color)
                    .accessibilityLabel(light.label)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 16)
    }
}

/// The light's few characters, counting each second while working.
struct StatusText: View {
    let session: SidebarSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: session.light == .working ? 1 : 30)) { context in
            if let text = session.statusText(at: context.date) {
                Text(text)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Connection state at the top of the sidebar, with Retry when the Mac can't be reached.
struct ConnectionHeader: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).lineLimit(1).accessibilityIdentifier("connection-state")
            Spacer()
            if showsRetry {
                Button("Retry") { client.reconnect() }
                    .font(.caption.weight(.semibold))
            }
        }
        .font(.caption)
        .textCase(nil)
    }

    private var text: String {
        switch client.state {
        case .idle: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected(let name): return "Connected to \(name)"
        case .reconnecting(let delay): return "Mac offline, retrying in \(Int(delay.rounded()))s"
        case .unauthorized(let message): return message
        }
    }

    private var color: Color {
        switch client.state {
        case .connected: return .green
        case .connecting: return .yellow
        case .idle, .reconnecting, .unauthorized: return .red
        }
    }

    private var showsRetry: Bool {
        switch client.state {
        case .reconnecting, .idle: return true
        default: return false
        }
    }
}

