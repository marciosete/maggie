import Foundation
import MaggieRemote
import UIKit

/// How long to wait before each reconnect: 1, 2, 4, 8, 16, then 30 seconds, with a little
/// jitter so devices don't all come back at once.
struct Backoff: Equatable {
    var attempt = 0
    static let maximum: TimeInterval = 30

    mutating func next(jitter: Double = Double.random(in: 0.9...1.1)) -> TimeInterval {
        let base = min(Self.maximum, pow(2, Double(attempt)))
        attempt += 1
        return base * jitter
    }

    mutating func reset() {
        attempt = 0
    }
}

/// The connection to one Mac: says hello, follows the sidebar, carries terminal frames,
/// and reconnects with backoff when the link drops.
@MainActor
final class RemoteClient: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case connected(hostName: String)
        case reconnecting(in: TimeInterval)

        /// The Mac answered that this device isn't paired any more.
        case unauthorized(String)
    }

    @Published private(set) var state: State = .idle

    var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    /// The APNs token the Mac sends notifications to, sent on every welcome.
    var pushToken: String? {
        didSet {
            if pushToken != oldValue, isConnected { sendPushToken() }
        }
    }

    private func sendPushToken() {
        guard let pushToken else { return }
        send(.registerPush(RegisterPush(token: pushToken, environment: PushNotifications.environment)))
    }
    @Published private(set) var sidebar: SidebarSnapshot?
    @Published private(set) var hostVersion: Int?

    /// What the connected Mac supports beyond the basics (`RemoteCapability`).
    @Published private(set) var capabilities: Set<String> = []
    @Published private(set) var board: BoardSnapshot?

    /// Moves a card on the Mac's board, and here at once so a drag lands where it was
    /// dropped; the Mac's board, which follows, settles it.
    func moveCard(_ move: MoveCard) {
        board?.move(move)
        send(.moveCard(move))
    }
    @Published private(set) var usage: RemoteUsageReport?

    /// The Mac's last refusal, for the view that asked.
    @Published private(set) var lastError: RemoteError?

    func clearError() {
        lastError = nil
    }

    /// The Mac and this device speak different versions of the protocol.
    enum VersionMismatch: Equatable {
        case updateMac
        case updateDevice
    }

    var versionMismatch: VersionMismatch? {
        Self.versionMismatch(host: hostVersion, device: RemoteProtocol.version)
    }

    static func versionMismatch(host: Int?, device: Int) -> VersionMismatch? {
        guard let host, host != device else { return nil }
        return host < device ? .updateMac : .updateDevice
    }

    /// The most recent round trip, measured with ping.
    @Published private(set) var roundTrip: TimeInterval?

    private var recentRoundTrips: [TimeInterval] = []

    /// The round trip of the last few pings, averaged, so one slow ping doesn't flip
    /// predictive typing on.
    var smoothedRoundTrip: TimeInterval? {
        recentRoundTrips.isEmpty ? nil : recentRoundTrips.reduce(0, +) / Double(recentRoundTrips.count)
    }

    /// Messages about sessions, for the views that wait on them.
    var onMessage: ((HostMessage) -> Void)?

    /// Terminal frames, by stream.
    var onFrame: ((RemoteFrame) -> Void)?

    /// Called each time a connection is welcomed, so open sessions can reopen.
    var onWelcome: (() -> Void)?

    /// Maggie's voice on this device: told of welcomes and drops, and given the voice's
    /// messages and frames.
    var voice: VoiceHandset?

    private(set) var host: PairedHost?
    private var socket: RemoteSocket?

    /// The sessions mirrored on this device, weakly.
    private var sessions: [WeakSession] = []

    private struct WeakSession {
        weak var session: TerminalSession?
    }

    func register(_ session: TerminalSession) {
        sessions = sessions.filter { $0.session != nil && $0.session !== session } + [WeakSession(session: session)]
    }

    func unregister(_ session: TerminalSession) {
        sessions = sessions.filter { $0.session != nil && $0.session !== session }
    }

    private var liveSessions: [TerminalSession] { sessions.compactMap(\.session) }
    private var backoff = Backoff()
    private var retry: Task<Void, Never>?
    private var pinger: Timer?
    private var pings: [UInt64: Date] = [:]
    private var waiters: [UUID: (HostMessage) -> Bool] = [:]

    var deviceName: String { UIDevice.current.name }

    // MARK: Connecting

    func connect(to host: PairedHost) {
        disconnect()
        self.host = host
        backoff.reset()
        open()
    }

    func disconnect() {
        retry?.cancel()
        retry = nil
        pinger?.invalidate()
        pinger = nil
        socket?.onState = nil
        socket?.close()
        socket = nil
        host = nil
        state = .idle
        voice?.connectionLost()
    }

    /// Drops the connection while the app is in the background, keeping the host.
    func suspend() {
        guard host != nil else { return }
        retry?.cancel()
        retry = nil
        pinger?.invalidate()
        pinger = nil
        socket?.onState = nil
        socket?.close()
        socket = nil
        state = .reconnecting(in: 0)
        voice?.connectionLost()
    }

    /// Connects again after `suspend`, or at once if waiting out a backoff. The welcome
    /// reopens the sessions shown, each with a fresh snapshot.
    func resume() {
        guard host != nil, !isConnected, state != .connecting else { return }
        reconnect()
    }

    /// Tries again now, as Retry does.
    func reconnect() {
        guard host != nil else { return }
        retry?.cancel()
        backoff.reset()
        open()
    }

    private func open() {
        guard let host else { return }
        socket?.onState = nil
        socket?.cancel()
        state = .connecting
        let socket = RemoteSocket(host: host.host, port: host.port, pinning: host.fingerprint, queue: .main)
        self.socket = socket
        socket.onState = { [weak self, weak socket] state in
            MainActor.assumeIsolated {
                guard let self, let socket, socket === self.socket else { return }
                switch state {
                case .ready:
                    socket.send(.hello(Hello(deviceToken: host.token, deviceName: self.deviceName)))
                case .closed:
                    self.dropped()
                case .connecting:
                    break
                }
            }
        }
        socket.onText = { [weak self] data in
            Self.deliver { self?.received(data) }
        }
        socket.onBinary = { [weak self] data in
            Self.deliver {
                guard let self, let frame = try? RemoteFrame(decoding: data) else { return }
                if frame.stream == RemoteProtocol.voiceStream {
                    self.voice?.received(frame)
                    return
                }
                self.liveSessions.first { $0.accepts(frame) }?.received(frame)
                self.onFrame?(frame)
            }
        }
        socket.start()
    }

    /// In debug builds, MAGGIE_SIMULATED_LATENCY (seconds) holds back everything the Mac
    /// sends, pongs included, to try the app on a slow link in the Simulator.
    private static let simulatedLatency: TimeInterval? = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MAGGIE_SIMULATED_LATENCY"].flatMap(TimeInterval.init)
        #else
        return nil
        #endif
    }()

    /// Runs what came from the Mac now, or after the simulated latency, in order.
    private nonisolated static func deliver(_ work: @escaping @MainActor () -> Void) {
        guard let latency = simulatedLatency else {
            MainActor.assumeIsolated { work() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + latency) {
            MainActor.assumeIsolated { work() }
        }
    }

    private func dropped() {
        pinger?.invalidate()
        pinger = nil
        socket = nil
        voice?.connectionLost()
        if case .unauthorized = state { return }
        guard host != nil else { return }
        let delay = backoff.next()
        state = .reconnecting(in: delay)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.open()
        }
    }

    // MARK: Messages

    func send(_ message: ClientMessage) {
        socket?.send(message)
    }

    func send(_ frame: RemoteFrame) {
        socket?.send(frame)
    }

    /// Sends `message` and waits for the first answer `match` accepts, or nil after
    /// `timeout`.
    func request<T>(_ message: ClientMessage, timeout: TimeInterval = 15, match: @escaping (HostMessage) -> T?) async -> T? {
        await withCheckedContinuation { continuation in
            let id = UUID()
            var finished = false
            waiters[id] = { reply in
                guard !finished, let value = match(reply) else { return false }
                finished = true
                continuation.resume(returning: value)
                return true
            }
            send(message)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard let self, !finished else { return }
                finished = true
                self.waiters[id] = nil
                continuation.resume(returning: nil)
            }
        }
    }

    private func received(_ data: Data) {
        guard let message = try? RemoteCoding.decode(HostMessage.self, from: data) else { return }
        switch message {
        case .welcome(let welcome):
            backoff.reset()
            hostVersion = welcome.protocolVersion
            capabilities = Set(welcome.capabilities)
            state = .connected(hostName: welcome.hostName)
            send(.subscribeSidebar)
            sendPushToken()
            startPinging()
            // A new connection mirrors nothing yet: open the sessions shown again.
            liveSessions.forEach { $0.open() }
            voice?.welcomed()
            onWelcome?()
        case .sidebar(let snapshot):
            sidebar = snapshot
        case .board(let snapshot):
            board = snapshot
        case .usage(let report):
            usage = report
        case .pong(let ping):
            if let sent = pings.removeValue(forKey: ping.nonce) {
                let measured = Date().timeIntervalSince(sent)
                roundTrip = measured
                recentRoundTrips = Array((recentRoundTrips + [measured]).suffix(3))
            }
        case .error(let error) where error.code == .unauthorized:
            state = .unauthorized(error.message)
        case .error(let error):
            lastError = error
        case .voiceState, .voiceTurn:
            voice?.received(message)
        default:
            break
        }

        for (id, waiter) in waiters where waiter(message) {
            waiters[id] = nil
        }
        liveSessions.forEach { $0.received(message) }
        onMessage?(message)
    }

    private func startPinging() {
        pinger?.invalidate()
        ping()
        pinger = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.ping() }
        }
    }

    private func ping() {
        let nonce = UInt64.random(in: .min ... .max)
        pings = pings.filter { Date().timeIntervalSince($0.value) < 30 }
        pings[nonce] = Date()
        send(.ping(Ping(nonce: nonce)))
    }

    // MARK: Pairing

    enum PairingError: LocalizedError {
        case refused(String)
        case unreachable(String)

        var errorDescription: String? {
            switch self {
            case .refused(let message): return message
            case .unreachable(let message): return "Couldn't reach the Mac: \(message)"
            }
        }
    }

    /// Pairs with the Mac in `invitation` and returns it, ready to keep.
    static func pair(_ invitation: PairingInvitation, deviceName: String) async throws -> PairedHost {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PairedHost, Error>) in
            let socket = RemoteSocket(host: invitation.host, port: invitation.port, pinning: invitation.fingerprint, queue: .main)
            var done = false
            func finish(_ result: Result<PairedHost, Error>) {
                guard !done else { return }
                done = true
                socket.onState = nil
                socket.close()
                continuation.resume(with: result)
            }
            socket.onState = { state in
                switch state {
                case .ready:
                    socket.send(.pair(PairRequest(code: invitation.code, deviceName: deviceName)))
                case .closed(let reason):
                    finish(.failure(PairingError.unreachable(reason ?? "the connection closed")))
                case .connecting:
                    break
                }
            }
            socket.onText = { data in
                switch try? RemoteCoding.decode(HostMessage.self, from: data) {
                case .paired(let paired):
                    finish(.success(PairedHost(
                        id: paired.deviceID,
                        name: invitation.name ?? paired.hostName,
                        host: invitation.host,
                        port: invitation.port,
                        fingerprint: invitation.fingerprint,
                        token: paired.deviceToken,
                        deviceID: paired.deviceID)))
                case .error(let error):
                    finish(.failure(PairingError.refused(error.message)))
                default:
                    break
                }
            }
            socket.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                finish(.failure(PairingError.unreachable("no answer")))
            }
        }
    }
}
