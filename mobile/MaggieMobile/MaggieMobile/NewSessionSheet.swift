import MaggieRemote
import SwiftUI

/// New Session: in the Mac's home folder for devices, in a folder found by browsing
/// inside it, or in one of the sidebar's folders, as the Mac's New Session there does.
/// Sidebar folders without a git checkout can't take one. With a window shown, it opens
/// there and offers that window's folders; with all of them, in the Mac's front window.
struct NewSessionSheet: View {
    @EnvironmentObject private var client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    var window: SidebarWindow?
    var created: (String) -> Void
    @State private var starter = SessionStarter()

    private var folders: [SidebarFolder] {
        client.sidebar?.folders(in: window?.id) ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = starter.error {
                    Text(error).foregroundStyle(.red)
                }
                if client.capabilities.contains(RemoteCapability.homeFolder) {
                    Section {
                        Button {
                            starter.start(NewSession(), key: "home", client: client, done: finish)
                        } label: {
                            HStack {
                                Label("Home", systemImage: "house")
                                Spacer()
                                if starter.starting == "home" { ProgressView() }
                            }
                        }
                        .disabled(starter.starting != nil)
                        .accessibilityIdentifier("new-session-home")
                        NavigationLink {
                            FolderBrowser(path: nil, starter: starter, done: finish)
                        } label: {
                            Label("Open a Folder…", systemImage: "folder.badge.plus")
                        }
                        .accessibilityIdentifier("browse-folders")
                    } footer: {
                        Text("Home is the folder set in Maggie's Settings › Mobile on the Mac.")
                    }
                }
                if let window {
                    Section {
                        Label("Opens in the \(window.title) window", systemImage: "macwindow")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Sidebar Folders") {
                    ForEach(folders) { folder in
                        Button {
                            starter.start(NewSession(folderID: folder.id), key: folder.id, client: client, done: finish)
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name)
                                    Text(folder.hasGit ? folder.abbreviatedPath : "No git repository")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if starter.starting == folder.id { ProgressView() }
                            }
                        }
                        .disabled(!folder.hasGit || starter.starting != nil)
                        .accessibilityIdentifier("folder-\(folder.name)")
                    }
                    if folders.isEmpty {
                        Text(window == nil ? "No folders are open in the Mac's sidebar." : "No folders are open in this window's sidebar.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { starter.windowID = window?.id }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func finish(_ sessionID: String) {
        created(sessionID)
        dismiss()
    }
}

/// Asks the Mac for a new session and keeps what happened, for the sheet and the
/// folder browser.
@MainActor
@Observable
final class SessionStarter {
    /// What is being started: a folder id, a path, or "home".
    private(set) var starting: String?
    private(set) var error: String?

    /// The window sessions open in; none for the Mac's front window.
    var windowID: String?

    func start(_ request: NewSession, key: String, client: RemoteClient, done: @escaping (String) -> Void) {
        var request = request
        request.windowID = request.windowID ?? windowID
        starting = key
        error = nil
        Task {
            let reply: Result<SessionCreated, RemoteError>? = await client.request(.newSession(request)) { message in
                switch message {
                case .sessionCreated(let created) where request.folderID == nil || created.folderID == request.folderID:
                    return .success(created)
                case .error(let error):
                    return .failure(error)
                default:
                    return nil
                }
            }
            starting = nil
            switch reply {
            case .success(let session): done(session.id)
            case .failure(let failure): error = failure.message
            case nil: error = "The Mac didn't answer."
            }
        }
    }
}

/// The Mac's folders inside its home folder for devices, one level at a time: open one
/// to go inside, or start a session in the one shown, which opens in the Mac's sidebar.
struct FolderBrowser: View {
    @EnvironmentObject private var client: RemoteClient
    let path: String?
    let starter: SessionStarter
    let done: (String) -> Void
    @State private var listing: FolderListing?
    @State private var failure: String?

    var body: some View {
        List {
            if let error = starter.error ?? failure {
                Text(error).foregroundStyle(.red)
            }
            if let listing {
                Section {
                    Button {
                        starter.start(NewSession(path: listing.path), key: listing.path, client: client, done: done)
                    } label: {
                        HStack {
                            Label("Start a Session Here", systemImage: "plus.rectangle.on.folder")
                            Spacer()
                            if starter.starting == listing.path { ProgressView() }
                        }
                    }
                    .disabled(starter.starting != nil)
                    .accessibilityIdentifier("start-here")
                } footer: {
                    Text("\(listing.displayPath) opens in the Mac's sidebar.")
                }
                Section {
                    ForEach(listing.entries) { entry in
                        NavigationLink {
                            FolderBrowser(path: entry.path, starter: starter, done: done)
                        } label: {
                            Label(entry.name, systemImage: entry.isRepository ? "folder.fill" : "folder")
                        }
                        .accessibilityIdentifier("browse-\(entry.name)")
                    }
                    if listing.entries.isEmpty {
                        Text("No folders inside.").foregroundStyle(.secondary)
                    }
                }
            } else if failure == nil {
                ProgressView()
            }
        }
        .navigationTitle(listing.map { ($0.displayPath as NSString).lastPathComponent } ?? "Folders")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        let reply: Result<FolderListing, RemoteError>? = await client.request(.listFolders(ListFolders(path: path))) { message in
            switch message {
            // The Mac answers with links resolved, so the path may read differently.
            case .folders(let listing): return .success(listing)
            case .error(let error): return .failure(error)
            default: return nil
            }
        }
        switch reply {
        case .success(let result): listing = result
        case .failure(let error): failure = error.message
        case nil: failure = "The Mac didn't answer."
        }
    }
}
