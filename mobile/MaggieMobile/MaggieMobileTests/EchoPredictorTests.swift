import Foundation
import Testing
@testable import Maggie

@MainActor
struct EchoPredictorTests {
    /// A shell at its prompt, as the device would mirror it.
    private func prompt() -> MirrorTerminal {
        let terminal = MirrorTerminal(columns: 20, rows: 3)
        terminal.write("$ ")
        return terminal
    }

    private func screen(_ terminal: MirrorTerminal) -> TerminalScreen {
        terminal.screen(force: true)!
    }

    /// A predictor that has seen the session echo once, so its guesses show.
    private func trusted(on terminal: MirrorTerminal) -> EchoPredictor {
        var predictor = EchoPredictor()
        predictor.typed("a", on: screen(terminal), allowed: true)
        terminal.write("a")
        predictor.reconcile(with: screen(terminal))
        #expect(predictor.trusted)
        return predictor
    }

    @Test func guessesShowAtOnceAndGoAsTheEchoArrives() {
        let terminal = prompt()
        var predictor = trusted(on: terminal)

        predictor.typed("ls", on: screen(terminal), allowed: true)
        #expect(predictor.visible.map(\.character) == ["l", "s"])
        #expect(predictor.visible.map(\.x) == [3, 4])

        // The echo comes back a character at a time, as over a slow link.
        terminal.write("l")
        predictor.reconcile(with: screen(terminal))
        #expect(predictor.visible.map(\.character) == ["s"])
        terminal.write("s")
        predictor.reconcile(with: screen(terminal))
        #expect(predictor.visible.isEmpty)
        // Nothing doubled: the screen has the echo once.
        #expect(terminal.plainText() == "$ als")
    }

    @Test func aContradictionDropsEveryGuessAndTheTrust() {
        let terminal = prompt()
        var predictor = trusted(on: terminal)
        predictor.typed("xyz", on: screen(terminal), allowed: true)

        // The program printed something else where the guesses were.
        terminal.write("Q")
        predictor.reconcile(with: screen(terminal))
        #expect(predictor.visible.isEmpty)
        #expect(!predictor.trusted)
        #expect(!terminal.plainText().contains("xyz"))
    }

    @Test func nothingShowsUntilTheSessionHasEchoed() {
        // A password prompt doesn't echo: guesses are made but never shown.
        let terminal = MirrorTerminal(columns: 20, rows: 3)
        terminal.write("Password: ")
        var predictor = EchoPredictor()
        predictor.typed("secret", on: screen(terminal), allowed: true)
        #expect(predictor.visible.isEmpty)
        predictor.reconcile(with: screen(terminal))
        #expect(predictor.visible.isEmpty)
        #expect(!predictor.trusted)

        // Unanswered guesses are given up on.
        predictor.reconcile(with: screen(terminal), now: Date().addingTimeInterval(EchoPredictor.patience + 1))
        #expect(predictor.predictions.isEmpty)
    }

    @Test func backspaceTakesBackAGuessOrClearsACell() {
        let terminal = prompt()
        var predictor = trusted(on: terminal)
        predictor.typed("lx", on: screen(terminal), allowed: true)
        predictor.backspace(on: screen(terminal), allowed: true)
        #expect(predictor.visible.map(\.character) == ["l"])

        terminal.write("l")
        predictor.reconcile(with: screen(terminal))
        predictor.backspace(on: screen(terminal), allowed: true)
        #expect(predictor.visible.count == 1)
        #expect(predictor.visible.first?.character == nil)
        #expect(predictor.visible.first?.x == 3)
        terminal.write("\u{8} \u{8}")
        predictor.reconcile(with: screen(terminal))
        #expect(predictor.visible.isEmpty)
        #expect(predictor.trusted)
    }

    @Test func theGateFollowsTheRoundTrip() {
        var predictor = EchoPredictor()
        #expect(!predictor.isActive(roundTrip: nil))
        #expect(!predictor.isActive(roundTrip: 0.02))
        #expect(predictor.isActive(roundTrip: 0.2))
        predictor.mode = .on
        #expect(predictor.isActive(roundTrip: 0.01))
        predictor.mode = .off
        #expect(!predictor.isActive(roundTrip: 0.5))
    }

    @Test func noGuessesWhereTheyCantBeRight() {
        let terminal = prompt()
        var predictor = trusted(on: terminal)

        // Not allowed: the alternate screen, a fast link, the setting.
        predictor.typed("q", on: screen(terminal), allowed: false)
        #expect(predictor.predictions.isEmpty)

        // Control characters and anything past the line's end start over.
        predictor.typed("a\u{7}", on: screen(terminal), allowed: true)
        #expect(predictor.predictions.isEmpty)
        predictor.typed(String(repeating: "w", count: 30), on: screen(terminal), allowed: true)
        #expect(predictor.predictions.isEmpty)
        #expect(predictor.trusted)
    }

    @Test func otherKeysStartOver() {
        let terminal = prompt()
        var predictor = trusted(on: terminal)
        predictor.typed("ab", on: screen(terminal), allowed: true)
        predictor.reset()
        #expect(predictor.visible.isEmpty)
        #expect(predictor.trusted)
    }
}
