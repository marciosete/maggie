import Foundation
import Testing
@testable import Ghostty

@Suite
struct RestoredAgentSessionTests {
    private static let restored = AgentSession.claude(ClaudeCodeSession(
        id: UUID(uuidString: "2f19b620-e06f-43d9-9cfe-fc93924c3c2d")!,
        cwd: "/Users/me/project"))
    private static let other = AgentSession.claude(ClaudeCodeSession(
        id: UUID(uuidString: "977b4f2c-1eac-498a-9d68-c338d75c4b34")!,
        cwd: "/Users/me/project"))

    /// A Mac that has just booted can take minutes to start twenty agents, or not start
    /// them at all. The terminal is saved with its session for as long as that takes.
    @Test func aRestoredSessionIsSavedUntilTheAgentRuns() {
        var session = RestoredAgentSession(Self.restored)
        for _ in 0..<100 {
            #expect(session.toSave(running: nil, canResume: { _ in true }) == Self.restored)
        }
    }

    /// Once the agent is seen, the terminal follows what runs in it: exiting the agent
    /// leaves a shell, and the session doesn't come back on the next launch.
    @Test func aSessionThatRanAndWasExitedStaysExited() {
        var session = RestoredAgentSession(Self.restored)
        #expect(session.toSave(running: Self.restored, canResume: { _ in true }) == Self.restored)
        #expect(session.toSave(running: nil, canResume: { _ in true }) == nil)
    }

    @Test func anotherSessionStartedInTheTerminalReplacesTheRestoredOne() {
        var session = RestoredAgentSession(Self.restored)
        #expect(session.toSave(running: Self.other, canResume: { _ in true }) == Self.other)
        #expect(session.toSave(running: nil, canResume: { _ in true }) == nil)
    }

    /// A session whose transcript is gone can't be resumed, so it isn't typed again at
    /// every launch.
    @Test func aSessionThatCanNoLongerBeResumedIsLetGo() {
        var session = RestoredAgentSession(Self.restored)
        #expect(session.toSave(running: nil, canResume: { _ in false }) == nil)
        #expect(session.toSave(running: nil, canResume: { _ in true }) == nil)
    }

    @Test func aTerminalRestoredWithoutASessionHasNone() {
        var session = RestoredAgentSession()
        #expect(session.toSave(running: nil, canResume: { _ in true }) == nil)
        #expect(session.toSave(running: Self.other, canResume: { _ in true }) == Self.other)
    }
}
