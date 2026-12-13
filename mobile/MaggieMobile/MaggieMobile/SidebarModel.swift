import MaggieRemote
import SwiftUI

/// One row of the device's sidebar: the Mac's tree as is, never re-sorted. Containers
/// (groups, folders, folder groups) carry their children.
struct SidebarNode: Identifiable, Equatable {
    enum Kind: Equatable {
        case session(SidebarSession)
        case group(SidebarGroup)
        case folder(SidebarFolder)
        case folderGroup(SidebarFolderGroup)
    }

    let id: String
    let kind: Kind
    var children: [SidebarNode]?

    /// Shown open: the Mac's own collapse state, unless searching.
    var expanded: Bool

    var session: SidebarSession? {
        if case .session(let session) = kind { return session }
        return nil
    }

    /// The light a collapsed container shows: the member that needs attention most.
    var light: SessionLight? {
        switch kind {
        case .session(let session): return session.light
        case .group(let group): return group.light
        case .folder(let folder): return folder.light
        case .folderGroup(let group): return SessionLight.mostUrgent(group.folders.compactMap(\.light))
        }
    }

    /// The nodes for a snapshot, of one window or all of them, keeping only sessions
    /// whose title has `query` and the containers that hold them. Searching opens every
    /// container.
    static func nodes(for snapshot: SidebarSnapshot, window: String? = nil, query: String = "") -> [SidebarNode] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return snapshot.rows(in: window).compactMap { node(for: $0, query: query) }
    }

    private static func node(for row: SidebarRow, query: String) -> SidebarNode? {
        let searching = !query.isEmpty
        switch row {
        case .session(let session):
            guard !searching || session.title.localizedCaseInsensitiveContains(query) else { return nil }
            return SidebarNode(id: row.id, kind: .session(session), children: nil, expanded: true)

        case .group(let group):
            let children = group.sessions.compactMap { node(for: .session($0), query: query) }
            guard !searching || !children.isEmpty else { return nil }
            return SidebarNode(id: row.id, kind: .group(group), children: children, expanded: searching || !group.collapsed)

        case .folder(let folder):
            let children = folder.rows.compactMap { node(for: $0, query: query) }
            // A folder with no sessions still shows, to start one in, unless searching.
            guard !searching || !children.isEmpty else { return nil }
            return SidebarNode(id: row.id, kind: .folder(folder), children: children, expanded: searching || !folder.collapsed)

        case .folderGroup(let group):
            let children = group.folders.compactMap { node(for: .folder($0), query: query) }
            guard !searching || !children.isEmpty else { return nil }
            return SidebarNode(id: row.id, kind: .folderGroup(group), children: children, expanded: searching || !group.collapsed)
        }
    }
}

extension SidebarSnapshot {
    /// The window `id` names while the Mac still has it.
    func shownWindow(_ id: String?) -> SidebarWindow? {
        id.flatMap(window(id:))
    }

    /// The rows of the window `id` names, or of every window when it names none or one
    /// the Mac no longer has.
    func rows(in id: String?) -> [SidebarRow] {
        shownWindow(id)?.rows ?? rows
    }

    /// The sessions of the window `id` names, or of every window.
    func sessions(in id: String?) -> [SidebarSession] {
        rows(in: id).flatMap(\.sessions)
    }

    /// The folders of the window `id` names, or of every window.
    func folders(in id: String?) -> [SidebarFolder] {
        rows(in: id).flatMap(\.folders)
    }
}

extension TabColorName {
    /// The system color of the same name the Mac fills tabs with.
    var color: Color {
        switch self {
        case .blue: return .blue
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .teal: return .teal
        case .graphite: return .gray
        }
    }
}

extension SessionLight {
    /// The Mac sidebar's symbol for the light, so it reads without telling colors apart.
    var symbolName: String {
        switch self {
        case .working: return "circle.dashed"
        case .waiting: return "exclamationmark.bubble"
        case .pending: return "pencil"
        case .unlanded: return "arrow.triangle.merge"
        case .clean: return "checkmark"
        }
    }
}

extension AgentKind {
    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
}
