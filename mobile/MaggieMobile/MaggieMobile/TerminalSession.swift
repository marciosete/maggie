import Foundation
import MaggieRemote

/// One session's terminal on this device: asks the Mac to mirror it, keeps the mirror
/// fed with the Mac's frames, and sends what is typed. Reopens itself after a reconnect,
/// which brings a fresh snapshot.
@MainActor
final class TerminalSession: ObservableObject {
    enum State: Equatable {
        case opening
        case live
        case closed(SessionClosed.Reason)
    }

    let id: String
    let terminal = MirrorTerminal()
    @Published private(set) var state: State = .opening

    /// Bumped whenever the terminal changed, for the view to draw.
    @Published private(set) var revision = 0

    private weak var client: RemoteClient?
    private var stream: UInt32?

    init(id: String, client: RemoteClient) {
        self.id = id
        self.client = client
        client.register(self)
        open()
    }

    /// Asks for the session now if connected; otherwise the welcome does.
    func open() {
        state = .opening
        stream = nil
        guard let client, client.isConnected else { return }
        client.send(.openSession(SessionRef(id: id)))
    }

    /// Stops mirroring; the session keeps running on the Mac.
    func leave() {
        guard !left else { return }
        left = true
        if client?.isConnected == true { client?.send(.leaveSession(SessionRef(id: id))) }
        client?.unregister(self)
        stream = nil
    }

    /// Mirrors again after `leave`, as when the view comes back.
    func resume() {
        guard left else { return }
        left = false
        client?.register(self)
        open()
    }

    private var left = false

    // MARK: Fitting

    /// The grid this device asked the Mac for, so lines wrap at its edge; none follows
    /// the Mac's own size.
    private(set) var wantedGrid: RemoteGrid?

    /// The session was used on the Mac, which took its size back: this device shows the
    /// Mac's width and asks for nothing until a pinch says otherwise.
    var macTookTheSize = false {
        didSet { if macTookTheSize != oldValue { revision &+= 1 } }
    }

    /// Asks the Mac to size the session to `grid`, or with none to give it its own size
    /// back. Only sent when it changes and the Mac can do it.
    func fit(_ grid: RemoteGrid?) {
        guard grid != wantedGrid else { return }
        wantedGrid = grid
        guard stream != nil else { return }
        sendFit(grid)
    }

    private func sendFit(_ grid: RemoteGrid?) {
        guard let client, client.isConnected, client.capabilities.contains(RemoteCapability.fitSession) else { return }
        client.send(.fitSession(FitSession(id: id, columns: grid?.columns, rows: grid?.rows)))
    }

    // MARK: From the Mac

    func received(_ message: HostMessage) {
        switch message {
        case .sessionOpened(let opened) where opened.id == id:
            stream = opened.stream
            terminal.resize(columns: opened.columns, rows: opened.rows)
            // A reopened mirror starts at the Mac's own size: ask for ours again.
            if let grid = wantedGrid { sendFit(grid) }
        case .fitReleased(let ref) where ref.id == id:
            wantedGrid = nil
            macTookTheSize = true
        case .sessionClosed(let closed) where closed.id == id && closed.reason != .left:
            if closed.reason == .overflow {
                open()
            } else {
                state = .closed(closed.reason)
            }
        default:
            break
        }
    }

    /// Whether `frame` is this session's.
    func accepts(_ frame: RemoteFrame) -> Bool {
        frame.stream == stream
    }

    func received(_ frame: RemoteFrame) {
        switch frame.kind {
        case .snapshot:
            predictor.reset()
            if let snapshot = frame.snapshot,
               terminal.restore(columns: snapshot.columns, rows: snapshot.rows, vt: snapshot.vt) {
                state = .live
            } else {
                // Couldn't read it: ask again.
                client?.send(.resyncSession(SessionRef(id: id)))
            }
        case .output:
            terminal.write(frame.payload)
        case .resize:
            if let size = frame.size { terminal.resize(columns: size.columns, rows: size.rows) }
        case .input, .voiceInput, .voiceOutput:
            // Nothing of a session's comes this way; the voice's frames go to the handset.
            return
        }
        revision &+= 1
    }

    // MARK: To the Mac

    /// Told of everything typed, whether or not it can go yet; tests watch the keyboard
    /// by it.
    var onSend: ((Data) -> Void)?

    func send(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        onSend?(bytes)
        guard let stream else { return }
        client?.send(RemoteFrame(stream: stream, kind: .input, payload: bytes))
    }

    func send(key: TerminalKey, modifiers: TerminalModifiers = []) {
        if key == .backspace, modifiers.isEmpty {
            predictor.backspace(on: lastScreen, allowed: predicting)
        } else {
            predictor.reset()
        }
        predicted()
        send(terminal.encode(key: key, modifiers: modifiers))
    }

    func send(text: String, control: Bool = false) {
        if control, let character = text.first, text.count == 1 {
            send(key: .character(character), modifiers: .control)
            return
        }
        predictor.typed(text, on: lastScreen, allowed: predicting)
        predicted()
        send(Data(text.utf8))
    }

    /// Scrolls the program on the Mac by `rows`, up when positive, as the Mac's scroll
    /// wheel does where there's no scrollback to move: wheel events to a program that
    /// asked for the mouse, else arrow keys on the alternate screen. False when
    /// neither applies and the scrollback here should move instead.
    func scrollProgram(by rows: Int, at cell: (x: Int, y: Int)) -> Bool {
        guard rows != 0 else { return true }
        let events = TerminalScroll.events(
            rows: rows,
            at: cell,
            mouse: terminal.mouseTracking,
            alternateScreen: terminal.isAlternateScreen,
            arrows: { [terminal] up in terminal.encode(key: up ? .up : .down) })
        guard let events else { return false }
        predictor.reset()
        predicted()
        send(events)
        return true
    }

    func paste(_ text: String) {
        predictor.reset()
        predicted()
        send(terminal.encodePaste(text))
    }

    // MARK: Predictive typing

    /// What is typed, shown before the Mac echoes it on a slow link.
    private(set) var predictor = EchoPredictor()

    /// What the view last drew, which guesses are placed on.
    private(set) var lastScreen: TerminalScreen?

    /// Whether guesses may be made now: the setting and round trip allow, and the
    /// primary screen shows at the bottom.
    private var predicting: Bool {
        predictor.mode = PredictiveTyping(rawValue: UserDefaults.standard.string(forKey: "PredictiveTyping") ?? "") ?? .auto
        return state == .live
            && predictor.isActive(roundTrip: client?.smoothedRoundTrip)
            && !terminal.isAlternateScreen
            && terminal.isAtBottom
    }

    /// The view drew a new screen: check the guesses against it.
    func screenChanged(_ screen: TerminalScreen) {
        lastScreen = screen
        let before = predictor
        predictor.reconcile(with: screen)
        if predictor != before { revision &+= 1 }
    }

    private func predicted() {
        revision &+= 1
    }
}

/// A terminal grid in cells.
struct RemoteGrid: Equatable {
    var columns: UInt16
    var rows: UInt16

    init(columns: UInt16, rows: UInt16) {
        self.columns = columns
        self.rows = rows
    }

    /// The grid `size` holds at `cell`'s size, at least one cell each way.
    init(fitting size: CGSize, cell: CGSize) {
        columns = UInt16(clamping: max(1, Int(size.width / max(cell.width, 1))))
        rows = UInt16(clamping: max(1, Int(size.height / max(cell.height, 1))))
    }
}
