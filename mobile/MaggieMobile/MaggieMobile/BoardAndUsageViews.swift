import MaggieRemote
import SwiftUI

/// The Mac's session board: its columns side by side, cards in each, moved with a
/// card's menu. With a window shown in the sidebar, it is that window's board. Like the
/// Mac's, it shows the work items, the sessions, or both together, starting with the
/// view the Mac shows. A column folds to a strip with its name down it, so the ones
/// being worked in have the room; tapping the strip opens it again.
struct BoardView: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var hosts: HostStore
    @Environment(\.dismiss) private var dismiss
    var open: (String) -> Void

    /// The view picked here; none follows the Mac's.
    @State private var picked: BoardMode?

    /// The columns folded on this device, kept here rather than followed from the Mac:
    /// a phone has room for fewer open columns than a Mac does.
    @AppStorage(CollapsedColumns.key) private var collapsedText = ""

    private var collapsed: Set<String> {
        CollapsedColumns.parse(collapsedText)
    }

    private func toggleCollapsed(_ id: String) {
        var set = collapsed
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        withAnimation(.easeInOut(duration: 0.18)) { collapsedText = CollapsedColumns.text(set) }
    }

    private var window: SidebarWindow? {
        client.sidebar?.shownWindow(hosts.windowID)
    }

    private var mode: BoardMode {
        picked ?? client.board?.mode ?? .together
    }

    var body: some View {
        NavigationStack {
            Group {
                if let board = client.board {
                    GeometryReader { geometry in
                        let folded = board.columns.filter { collapsed.contains($0.id) }.count
                        let layout = BoardLayout(
                            boardWidth: geometry.size.width, columns: board.columns.count, collapsed: folded)
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: BoardLayout.spacing) {
                                ForEach(board.columns) { column in
                                    let isCollapsed = collapsed.contains(column.id)
                                    BoardColumnView(
                                        column: column, board: board, mode: mode, isCollapsed: isCollapsed,
                                        toggleCollapsed: { toggleCollapsed(column.id) },
                                        open: { id in
                                            open(id)
                                            dismiss()
                                        })
                                        .frame(width: isCollapsed ? BoardLayout.collapsedColumn : layout.openWidth)
                                }
                            }
                            .padding(BoardLayout.spacing)
                            .frame(minHeight: geometry.size.height, alignment: .top)
                        }
                        .scrollDisabled(!layout.scrolls)
                    }
                } else {
                    ProgressView("Loading the board…")
                }
            }
            .navigationTitle(window.map { "Board · \($0.title)" } ?? "Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Picker("Show", selection: Binding(get: { mode }, set: { picked = $0 })) {
                        ForEach(BoardMode.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("board-mode")
                }
            }
            .onAppear { client.send(.fetchBoard(FetchBoard(windowID: window?.id))) }
        }
    }
}

/// How the board's columns share its width: the open ones share what the collapsed
/// strips leave, down to the narrowest, past which the board scrolls sideways.
struct BoardLayout: Equatable {
    static let narrowestColumn: CGFloat = 280
    static let collapsedColumn: CGFloat = 44
    static let spacing: CGFloat = 12

    var openWidth: CGFloat
    var scrolls: Bool

    init(boardWidth: CGFloat, columns: Int, collapsed: Int) {
        let columns = max(0, columns)
        let collapsed = min(max(0, collapsed), columns)
        let open = columns - collapsed
        let room = boardWidth - 2 * Self.spacing - CGFloat(max(0, columns - 1)) * Self.spacing
            - CGFloat(collapsed) * Self.collapsedColumn
        if open > 0 {
            let shared = room / CGFloat(open)
            openWidth = max(Self.narrowestColumn, shared)
            scrolls = shared < Self.narrowestColumn
        } else {
            openWidth = Self.narrowestColumn
            scrolls = room < 0
        }
    }
}

/// The folded columns as this device keeps them: their ids, one a line.
enum CollapsedColumns {
    static let key = "BoardCollapsedColumns"

    static func parse(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
    }

    static func text(_ columns: Set<String>) -> String {
        columns.sorted().joined(separator: "\n")
    }
}

/// One column of the board: its work items, then its sessions, scrolling on their own.
/// A card dragged from another column and dropped here moves to this one. Collapsed, it
/// is a strip with the column's icon, how many cards it holds and its name read
/// downwards; a drop still lands in it.
struct BoardColumnView: View {
    @EnvironmentObject private var client: RemoteClient
    let column: BoardColumn
    let board: BoardSnapshot
    let mode: BoardMode
    var isCollapsed = false
    var toggleCollapsed: () -> Void = {}
    var open: (String) -> Void
    @State private var targeted = false

    private var color: Color {
        column.color?.color ?? .primary
    }

    var body: some View {
        let items = board.items(in: column.id, mode: mode)
        let sessions = board.sessions(in: column.id, mode: mode)
        let count = items.count + sessions.count
        Group {
            if isCollapsed {
                collapsed(count: count)
            } else {
                open(items: items, sessions: sessions, count: count)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(targeted ? 0.9 : 0.5), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(column.color?.color ?? .accentColor, lineWidth: targeted ? 2 : 0)
        }
        .dropDestination(for: String.self) { payloads, _ in
            let moves = payloads.compactMap(BoardDrag.init(payload:)).filter { $0.column != column.id }
            moves.forEach { client.moveCard(MoveCard(kind: $0.kind, id: $0.id, column: column.id)) }
            return !moves.isEmpty
        } isTargeted: { targeted = $0 }
        .accessibilityIdentifier("board-column-\(column.id)")
    }

    private func collapsed(count: Int) -> some View {
        Button(action: toggleCollapsed) {
            VStack(spacing: 10) {
                Image(systemName: column.icon)
                    .font(.headline)
                    .foregroundStyle(color)
                Text("\(count)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.primary.opacity(0.1)))
                VerticalText(column.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(column.label), collapsed, \(count) card\(count == 1 ? "" : "s")")
        .accessibilityHint("Expands the column")
        .accessibilityIdentifier("board-column-\(column.id)-expand")
    }

    private func open(items: [BoardCard], sessions: [BoardCard], count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(column.label, systemImage: column.icon)
                        .font(.headline)
                        .foregroundStyle(color)
                    Text("\(count) card\(count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: toggleCollapsed) {
                    Image(systemName: "arrow.right.and.line.vertical.and.arrow.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Collapse \(column.label)")
                .accessibilityIdentifier("board-column-\(column.id)-collapse")
            }
            ScrollView(.vertical) {
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        let nested = mode == .together ? board.sessions(of: item) : []
                        WorkItemCardView(item: item, sessions: nested, open: open)
                            .onTapGesture { if let first = item.sessionIDs.first { open(first) } }
                            .modifier(BoardCardActions(card: item, column: column, columns: board.columns))
                    }
                    ForEach(sessions) { session in
                        SessionCardView(card: session)
                            .onTapGesture { open(session.id) }
                            .modifier(BoardCardActions(card: session, column: column, columns: board.columns))
                    }
                    if items.isEmpty && sessions.isEmpty {
                        Text("Empty")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                    .foregroundStyle(.quaternary))
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
        }
        .padding(10)
    }
}

/// Text read downwards, as a collapsed column's name: it takes as much height as the
/// text is wide, and as much width as it is tall.
struct VerticalText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Turned {
            Text(text)
                .lineLimit(1)
                .fixedSize()
                .rotationEffect(.degrees(90))
        }
    }

    /// Lays its one child out with its width and height swapped, so a child turned a
    /// quarter by `rotationEffect`, which doesn't change its layout, fits where it shows.
    private struct Turned: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let child = subviews.first else { return .zero }
            let size = child.sizeThatFits(ProposedViewSize(width: proposal.height, height: proposal.width))
            return CGSize(width: size.height, height: size.width)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let child = subviews.first else { return }
            let size = child.sizeThatFits(ProposedViewSize(width: proposal.height, height: proposal.width))
            child.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(size))
        }
    }
}

/// A card's drag and its Move To menu.
struct BoardCardActions: ViewModifier {
    @EnvironmentObject private var client: RemoteClient
    let card: BoardCard
    let column: BoardColumn
    let columns: [BoardColumn]

    func body(content: Content) -> some View {
        content
            .draggable(BoardDrag(card: card).payload) {
                Text(card.title).font(.subheadline).padding(8).frame(width: 260, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
            }
            .contextMenu {
                Menu("Move To") {
                    ForEach(columns.filter { $0.id != column.id }) { target in
                        Button(target.label) {
                            client.moveCard(MoveCard(kind: card.kind, id: card.id, column: target.id))
                        }
                    }
                }
            }
    }
}

/// A card being dragged, carried as text: its kind, id and the column it came from.
struct BoardDrag: Equatable {
    var kind: BoardCard.Kind
    var id: String
    var column: String

    init(card: BoardCard) {
        kind = card.kind
        id = card.id
        column = card.column
    }

    init?(payload: String) {
        let parts = payload.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "maggie-card", let kind = BoardCard.Kind(rawValue: String(parts[1])) else {
            return nil
        }
        self.kind = kind
        column = String(parts[2])
        id = String(parts[3])
    }

    var payload: String { "maggie-card\n\(kind.rawValue)\n\(column)\n\(id)" }
}

/// A work item as the Mac's board draws it: filled with its color, its title, its
/// color's label, and its sessions inside when shown together, or how many it has.
struct WorkItemCardView: View {
    let item: BoardCard
    let sessions: [BoardCard]
    var open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if sessions.isEmpty, !item.sessionIDs.isEmpty {
                    Label("\(item.sessionIDs.count)", systemImage: "terminal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(item.sessionIDs.count == 1 ? "1 session linked" : "\(item.sessionIDs.count) sessions linked")
                }
            }
            if let label = item.colorLabel, let color = item.color {
                HStack(spacing: 4) {
                    Circle().fill(color.color).frame(width: 7, height: 7)
                    Text(label).lineLimit(1)
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.primary.opacity(0.12)))
            }
            ForEach(sessions) { session in
                SessionCardView(card: session)
                    .onTapGesture { open(session.id) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(fill, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Work item, \(item.title)")
    }

    /// A card given a color is filled with it, as on the Mac; one without keeps a faint fill.
    private var fill: Color {
        item.color.map { $0.color.opacity(0.4) } ?? .primary.opacity(0.065)
    }
}

/// A session as the Mac's board draws it: its light and title, with its folder, branch
/// and model as the sidebar knows them, and its color along the edge.
struct SessionCardView: View {
    @EnvironmentObject private var client: RemoteClient
    let card: BoardCard

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(card.color?.color ?? .secondary.opacity(0.4))
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    LightDot(light: card.light)
                    Text(card.title.isEmpty ? "Terminal" : card.title).font(.subheadline).lineLimit(2)
                }
                if !details.isEmpty {
                    Text(details).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .fixedSize(horizontal: false, vertical: true)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the session")
    }

    private var details: String {
        guard let session = client.sidebar?.session(id: card.id) else { return "" }
        var parts: [String] = []
        if let folder = session.abbreviatedDirectory { parts.append((folder as NSString).lastPathComponent) }
        if let branch = session.branch { parts.append(session.isWorktree ? "⑂ \(branch)" : branch) }
        if let model = session.model { parts.append(model) }
        return parts.joined(separator: " · ")
    }
}

/// The usage panel's figures, as the Mac's status bar sums them.
struct UsageView: View {
    @EnvironmentObject private var client: RemoteClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let usage = client.usage {
                    List {
                        Section(usage.rangeLabel) {
                            LabeledContent("Cost", value: UsageFormat.cost(usage.costUsd))
                            LabeledContent("Tokens", value: UsageFormat.tokens(usage.tokens))
                            LabeledContent("Sessions", value: "\(usage.sessions)")
                        }
                        Section("Latest") {
                            LabeledContent("Cost", value: UsageFormat.cost(usage.latestCostUsd))
                            LabeledContent("Tokens", value: UsageFormat.tokens(usage.latestTokens))
                        }
                        Section("By Model") {
                            ForEach(usage.models) { model in
                                LabeledContent {
                                    Text("\(UsageFormat.cost(model.costUsd)) · \(UsageFormat.tokens(model.tokens))")
                                } label: {
                                    Text(model.model)
                                    Text(model.provider.capitalized).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if let error = client.lastError {
                    ContentUnavailableView("No Usage", systemImage: "chart.line.uptrend.xyaxis", description: Text(error.message))
                } else {
                    ProgressView("Reading usage on the Mac…")
                }
            }
            .navigationTitle("Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                client.clearError()
                client.send(.fetchUsage)
            }
        }
    }
}

enum UsageFormat {
    static func cost(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }

    static func tokens(_ value: Int) -> String {
        switch value {
        case 1_000_000_000...: return String(format: "%.1fB", Double(value) / 1_000_000_000)
        case 1_000_000...: return String(format: "%.1fM", Double(value) / 1_000_000)
        case 1_000...: return String(format: "%.1fK", Double(value) / 1_000)
        default: return "\(value)"
        }
    }
}

/// A session's last lines, for its preview.
struct SessionPeekView: View {
    @EnvironmentObject private var client: RemoteClient
    let id: String
    @State private var lines: [String]?

    var body: some View {
        ScrollView {
            Text(lines?.joined(separator: "\n") ?? "Loading…")
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .frame(width: 420, height: 320)
        .task {
            lines = await client.request(.peekSession(SessionRef(id: id)), timeout: 5) { message in
                if case .sessionPeek(let peek) = message, peek.id == id { return peek.lines }
                return nil
            } ?? ["The Mac didn't answer."]
        }
    }
}

/// Answers a session that waits without opening it: mirrors it just long enough to send
/// the reply.
@MainActor
enum QuickReply {
    static func send(_ text: String, to id: String, client: RemoteClient) {
        let session = TerminalSession(id: id, client: client)
        Task {
            for _ in 0..<50 where session.state != .live {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if session.state == .live { session.send(text: text) }
            try? await Task.sleep(for: .milliseconds(300))
            session.leave()
        }
    }
}
