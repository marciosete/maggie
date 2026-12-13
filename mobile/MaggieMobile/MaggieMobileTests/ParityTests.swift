import Foundation
import MaggieRemote
import Testing
@testable import Maggie

@MainActor
struct ParityTests {
    @Test func boardColumnsKeepTheirCardsInOrder() {
        let board = BoardSnapshot(
            columns: [
                BoardColumn(id: "todo", label: "To Do", color: .blue, icon: "circle"),
                BoardColumn(id: "done", label: "Done", color: .green, icon: "checkmark.circle"),
            ],
            cards: [
                BoardCard(kind: .workItem, id: "w1", title: "First", column: "todo"),
                BoardCard(kind: .session, id: "s1", title: "Second", column: "todo", light: .working),
                BoardCard(kind: .session, id: "s2", title: "Shipped", column: "done"),
            ])
        #expect(board.cards(in: "todo").map(\.title) == ["First", "Second"])
        #expect(board.cards(in: "done").map(\.id) == ["s2"])
        #expect(board.cards(in: "gone").isEmpty)
    }

    @Test func aDraggedCardSaysWhatAndWhereFrom() throws {
        let card = BoardCard(kind: .workItem, id: "w-1", title: "Mobile", column: "todo")
        let drag = try #require(BoardDrag(payload: BoardDrag(card: card).payload))
        #expect(drag == BoardDrag(card: card))
        #expect(drag.kind == .workItem && drag.id == "w-1" && drag.column == "todo")
        // Text dropped from elsewhere isn't a card.
        #expect(BoardDrag(payload: "hello") == nil)
        #expect(BoardDrag(payload: "maggie-card\nnope\ntodo\nw-1") == nil)
    }

    /// Open columns share what the folded strips leave; the board scrolls once they
    /// would be narrower than the narrowest column.
    @Test func openColumnsShareWhatCollapsedOnesLeave() {
        let wide = BoardLayout(boardWidth: 1200, columns: 4, collapsed: 0)
        // 1200 less the edges (24) and the three gaps (36), shared by four.
        #expect(wide.openWidth == 285)
        #expect(!wide.scrolls)

        let phone = BoardLayout(boardWidth: 390, columns: 4, collapsed: 0)
        #expect(phone.openWidth == BoardLayout.narrowestColumn)
        #expect(phone.scrolls)

        // Three folded: the one open column has the rest, and the board fits again.
        let folded = BoardLayout(boardWidth: 500, columns: 4, collapsed: 3)
        // 500 less the edges, the gaps and three strips of 44.
        #expect(folded.openWidth == 308)
        #expect(!folded.scrolls)

        let all = BoardLayout(boardWidth: 390, columns: 4, collapsed: 4)
        #expect(!all.scrolls)
        #expect(BoardLayout(boardWidth: 100, columns: 4, collapsed: 4).scrolls)
    }

    @Test func collapsedColumnsAreKeptALineEach() {
        #expect(CollapsedColumns.parse("") == [])
        #expect(CollapsedColumns.parse("todo\ndone") == ["todo", "done"])
        #expect(CollapsedColumns.text(["done", "todo"]) == "done\ntodo")
        #expect(CollapsedColumns.parse(CollapsedColumns.text(["in-review"])) == ["in-review"])
    }

    @Test func usageFiguresReadShort() {
        #expect(UsageFormat.tokens(950) == "950")
        #expect(UsageFormat.tokens(12_300) == "12.3K")
        #expect(UsageFormat.tokens(4_560_000) == "4.6M")
        #expect(UsageFormat.tokens(18_313_900_000) == "18.3B")
        #expect(UsageFormat.cost(nil) == "—")
        #expect(UsageFormat.cost(3.456).contains("3.46"))
    }

    @Test func anOlderSideIsAskedToUpdate() {
        #expect(RemoteClient.versionMismatch(host: nil, device: 2) == nil)
        #expect(RemoteClient.versionMismatch(host: 2, device: 2) == nil)
        #expect(RemoteClient.versionMismatch(host: 1, device: 2) == .updateMac)
        #expect(RemoteClient.versionMismatch(host: 3, device: 2) == .updateDevice)
    }
}
