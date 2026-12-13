import Foundation
import Testing
import UIKit
@testable import Maggie

struct TerminalTextDocumentTests {
    @Test func typingSendsWhatIsTyped() {
        var document = TerminalTextDocument()
        #expect(document.insert("ls") == .init(text: "ls"))
        #expect(document.insert(" -la") == .init(text: " -la"))
        #expect(document.text == "ls -la")
    }

    /// Dictation types what it heard, then corrects a word: the line on the Mac follows.
    @Test func aDictationCorrectionBecomesBackspacesAndText() {
        var document = TerminalTextDocument()
        #expect(document.insert("fix the wold") == .init(text: "fix the wold"))
        let edit = document.replace(NSRange(location: 8, length: 4), with: "world")
        #expect(edit == .init(backspaces: 2, text: "rld"))
        #expect(document.text == "fix the world")
    }

    @Test func aCompositionWaitsUntilCommitted() {
        var document = TerminalTextDocument()
        #expect(document.setMarked("n", selectedRange: NSRange(location: 1, length: 0)).isEmpty)
        #expect(document.setMarked("ni", selectedRange: NSRange(location: 2, length: 0)).isEmpty)
        #expect(document.insert("に") == .init(text: "に"))
        #expect(document.marked == nil)

        #expect(document.setMarked("ok", selectedRange: NSRange(location: 2, length: 0)).isEmpty)
        #expect(document.unmark() == .init(text: "ok"))
        #expect(document.text == "にok")
    }

    @Test func deletingPastTheDocumentGoesToTheTerminal() {
        var document = TerminalTextDocument()
        #expect(document.deleteBackward() == nil)
        _ = document.insert("a👍🏽")
        // One character back, however many UTF-16 units it takes.
        #expect(document.deleteBackward() == .init(backspaces: 1))
        #expect(document.deleteBackward() == .init(backspaces: 1))
        #expect(document.deleteBackward() == nil)
    }

    @Test func deletingASelectionDeletesItAll() {
        var document = TerminalTextDocument()
        _ = document.insert("hello world")
        document.select(NSRange(location: 6, length: 5))
        #expect(document.deleteBackward() == .init(backspaces: 5))
        #expect(document.text == "hello ")
    }

    @Test func rangesOutsideTheDocumentAreClamped() {
        var document = TerminalTextDocument()
        _ = document.insert("abc")
        #expect(document.replace(NSRange(location: 10, length: 5), with: "d") == .init(text: "d"))
        #expect(document.text(in: NSRange(location: -2, length: 99)) == "abcd")
    }
}

/// A hardware key for a test: UIKit makes these only for real presses.
final class StubKey: UIKey {
    private let code: UIKeyboardHIDUsage
    private let typed: String
    private let flags: UIKeyModifierFlags

    init(_ code: UIKeyboardHIDUsage, _ typed: String = "", flags: UIKeyModifierFlags = []) {
        self.code = code
        self.typed = typed
        self.flags = flags
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override var keyCode: UIKeyboardHIDUsage { code }
    override var characters: String { typed }
    override var charactersIgnoringModifiers: String { typed }
    override var modifierFlags: UIKeyModifierFlags { flags }
}

final class StubPress: UIPress {
    private let stub: UIKey

    init(_ key: UIKey) {
        stub = key
        super.init()
    }

    override var key: UIKey? { stub }
}

/// The terminal view's keyboard, watched by what its session sends.
@MainActor
final class TerminalKeyboardTests {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    let session = TerminalSession(id: "test", client: RemoteClient())
    var sent: [(time: Date, bytes: Data)] = []

    /// What a key held on the hardware keyboard is said to be, as the Game Controller
    /// framework would; nil, it can't tell.
    var keysDown: [UIKeyboardHIDUsage: Bool]? = nil

    init() {
        view.session = session
        session.onSend = { [unowned self] in sent.append((Date(), $0)) }
        view.keyRepeat = HeldKeyRepeater(delay: 0.05, interval: 0.02) { [unowned self] in keysDown?[$0] }
    }

    var backspace: Data { session.terminal.encode(key: .backspace) }
    var output: [Data] { sent.map(\.bytes) }

    func count(_ bytes: Data) -> Int { output.filter { $0 == bytes }.count }

    func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    func press(_ press: UIPress) { view.pressesBegan([press], with: nil) }
    func release(_ press: UIPress) { view.pressesEnded([press], with: nil) }

    @Test func aHeldBackspaceKeepsDeletingUntilLetGo() {
        let delete = StubPress(StubKey(.keyboardDeleteOrBackspace))
        press(delete)
        #expect(count(backspace) == 1)
        spin(0.3)
        let held = count(backspace)
        #expect(held >= 5)
        release(delete)
        spin(0.15)
        #expect(count(backspace) == held)
    }

    /// UIKit can cancel a press while the key is still down; the keyboard says when it
    /// comes up.
    @Test func aCancelledPressRepeatsWhileTheKeyIsDown() {
        keysDown = [.keyboardDeleteOrBackspace: true]
        let delete = StubPress(StubKey(.keyboardDeleteOrBackspace))
        press(delete)
        view.pressesCancelled([delete], with: nil)
        spin(0.3)
        let held = count(backspace)
        #expect(held >= 5)
        keysDown = [.keyboardDeleteOrBackspace: false]
        spin(0.15)
        #expect(count(backspace) <= held + 1)
        let after = count(backspace)
        spin(0.15)
        #expect(count(backspace) == after)
    }

    /// A delete the text system takes without a press reaching the view still repeats
    /// while the hardware key is down, and the text system's own repeats don't add to it.
    @Test func aHardwareDeleteTheTextSystemTookRepeats() {
        keysDown = [.keyboardDeleteOrBackspace: true]
        view.deleteBackward()
        spin(0.3)
        view.deleteBackward()
        view.deleteBackward()
        let held = count(backspace)
        #expect(held >= 5)
        keysDown = [.keyboardDeleteOrBackspace: false]
        spin(0.1)
        let after = count(backspace)
        spin(0.15)
        #expect(count(backspace) == after)
    }

    /// The on-screen keyboard repeats its own delete key: one call, one delete.
    @Test func anOnScreenDeleteIsOneDelete() {
        view.deleteBackward()
        spin(0.3)
        #expect(count(backspace) == 1)
        keysDown = [.keyboardDeleteOrBackspace: false]
        view.deleteBackward()
        spin(0.3)
        #expect(count(backspace) == 2)
    }

    /// Claude Code takes a held Space for talking once five spaces come each within
    /// 120 ms of the last, and stops listening 200 ms after the last.
    @Test func aHeldSpaceStreamsSpacesFastEnoughForHoldToTalk() {
        view.keyRepeat = HeldKeyRepeater { _ in nil }
        let space = StubPress(StubKey(.keyboardSpacebar, " "))
        press(space)
        // The text system types the press itself.
        view.insertText(" ")
        spin(1.0)
        // Its own repeats, if it makes any, don't add to these.
        let before = count(Data(" ".utf8))
        view.insertText(" ")
        #expect(count(Data(" ".utf8)) == before)
        release(space)
        spin(0.2)

        let spaces = sent.filter { $0.bytes == Data(" ".utf8) }.map(\.time)
        #expect(spaces.count >= 10)
        let gaps = zip(spaces.dropFirst(2), spaces.dropFirst()).map { $0.timeIntervalSince($1) }
        #expect((gaps.max() ?? 1) < 0.12)
        #expect(count(Data(" ".utf8)) == spaces.count)
    }

    @Test func aTappedSpaceIsOneSpace() {
        let space = StubPress(StubKey(.keyboardSpacebar, " "))
        press(space)
        view.insertText(" ")
        release(space)
        spin(0.2)
        #expect(output == [Data(" ".utf8)])
    }

    /// While an input method composes, Space picks a candidate: it isn't repeated.
    @Test func spaceDoesNotRepeatWhileComposing() {
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        let space = StubPress(StubKey(.keyboardSpacebar, " "))
        press(space)
        spin(0.3)
        release(space)
        #expect(output.isEmpty)
    }

    @Test func commandSpaceIsLeftAlone() {
        let space = StubPress(StubKey(.keyboardSpacebar, " ", flags: .command))
        press(space)
        spin(0.3)
        release(space)
        #expect(output.isEmpty)
    }

    /// Dictation through the text system: what it heard, then its correction.
    @Test func dictationTypesAndCorrects() throws {
        view.insertText("fix the wold")
        let start = try #require(view.position(from: view.beginningOfDocument, offset: 8))
        let end = try #require(view.position(from: start, offset: 4))
        let word = try #require(view.textRange(from: start, to: end))
        #expect(view.text(in: word) == "wold")
        view.replace(word, withText: "world")
        #expect(output == [Data("fix the wold".utf8), backspace, backspace, Data("rld".utf8)])
    }

    @Test func returnStartsTheDocumentAgain() {
        view.insertText("ls")
        view.insertText("\n")
        #expect(view.document.isEmpty)
        view.deleteBackward()
        #expect(output.last == backspace)
    }
}
