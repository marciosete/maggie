import Foundation
import MaggieRemote

// remote-cli: a command-line Maggie Mobile.
//
//   remote-cli pair <maggie://pair?...> [device name]
//   remote-cli sidebar [--watch]
//   remote-cli new <folder name or id>
//   remote-cli close <session id> [--force]
//   remote-cli tail <session id> [--seconds N]
//   remote-cli send <session id> <text> [--no-return]
//   remote-cli home | open-folder <path> | folders [path]
//   remote-cli fit <session id> <columns> <rows> | fit <session id> off
//
// The paired Mac and its token are kept in
// ~/Library/Application Support/maggie-remote-cli/host.json.

struct SavedHost: Codable {
    var host: String
    var port: UInt16
    var fingerprint: CertificateFingerprint
    var token: String
    var deviceID: String
    var hostName: String

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("maggie-remote-cli", isDirectory: true)
            .appendingPathComponent("host.json")
    }

    static func load() -> SavedHost? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? RemoteCoding.decode(SavedHost.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try RemoteCoding.encode(self).write(to: Self.file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.file.path)
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("remote-cli: \(message)\n".utf8))
    exit(1)
}

func usage() -> Never {
    fail("""
    usage:
      remote-cli pair <maggie://pair?...> [device name]
      remote-cli sidebar [--watch]
      remote-cli new <folder name or id>
      remote-cli close <session id> [--force]
      remote-cli tail <session id> [--seconds N]
      remote-cli send <session id> <text> [--no-return]
      remote-cli home | open-folder <path> | folders [path]
      remote-cli fit <session id> <columns> <rows> | fit <session id> off
    """)
}

/// One connection to the Mac, driving a command until it calls `finish`.
final class Session {
    let socket: RemoteSocket
    let queue = DispatchQueue(label: "remote-cli")
    var onMessage: ((HostMessage) -> Void)?
    var onFrame: ((RemoteFrame) -> Void)?
    var onReady: (() -> Void)?

    init(host: String, port: UInt16, fingerprint: CertificateFingerprint) {
        socket = RemoteSocket(host: host, port: port, pinning: fingerprint, queue: queue)
        socket.onState = { [weak self] state in
            switch state {
            case .ready: self?.onReady?()
            case .closed(let reason): fail("connection closed\(reason.map { ": \($0)" } ?? "")")
            case .connecting: break
            }
        }
        socket.onText = { [weak self] data in
            do {
                let message = try RemoteCoding.decode(HostMessage.self, from: data)
                if case .error(let error) = message { fail("\(error.code.rawValue): \(error.message)") }
                self?.onMessage?(message)
            } catch {
                FileHandle.standardError.write(Data("remote-cli: unreadable message: \(error)\n".utf8))
            }
        }
        socket.onBinary = { [weak self] data in
            guard let frame = try? RemoteFrame(decoding: data) else { return }
            self?.onFrame?(frame)
        }
    }

    func start(timeout: TimeInterval?) {
        socket.start()
        if let timeout {
            queue.asyncAfter(deadline: .now() + timeout) { fail("timed out") }
        }
    }

    func send(_ message: ClientMessage) {
        socket.send(message)
    }

    func finish() -> Never {
        socket.close()
        exit(0)
    }
}

/// Connects to the saved Mac, says hello, and hands over once welcomed.
func connected(timeout: TimeInterval? = 15, _ body: @escaping (Session, SavedHost) -> Void) {
    guard let saved = SavedHost.load() else { fail("not paired; run remote-cli pair <url> first") }
    let session = Session(host: saved.host, port: saved.port, fingerprint: saved.fingerprint)
    var welcomed = false
    session.onReady = {
        session.send(.hello(Hello(deviceToken: saved.token, deviceName: Host.current().localizedName ?? "remote-cli")))
    }
    let handOver = session.onMessage
    session.onMessage = { message in
        if !welcomed, case .welcome(let welcome) = message {
            welcomed = true
            FileHandle.standardError.write(Data("connected to \(welcome.hostName)\n".utf8))
            body(session, saved)
            return
        }
        handOver?(message)
    }
    session.start(timeout: timeout)
}

func printSidebar(_ snapshot: SidebarSnapshot) {
    func line(_ session: SidebarSession, indent: String) {
        let light = session.light.map { "[\($0.rawValue)]" } ?? "[-]"
        var details = [session.agent?.rawValue, session.model, session.branch, session.statusText(at: Date())].compactMap { $0 }
        if session.isWorktree { details.append("worktree") }
        print("\(indent)\(light) \(session.title)  \(details.joined(separator: " · "))  id=\(session.id)")
    }
    func printRows(_ rows: [SidebarRow], indent: String) {
        for row in rows {
            switch row {
            case .session(let session): line(session, indent: indent)
            case .group(let group):
                print("\(indent)▸ \(group.name)\(group.collapsed ? " (collapsed)" : "")")
                group.sessions.forEach { line($0, indent: indent + "  ") }
            case .folder(let folder):
                print("\(indent)📁 \(folder.name)  \(folder.abbreviatedPath)\(folder.hasGit ? "" : "  (no git)")  id=\(folder.id)")
                printRows(folder.rows, indent: indent + "  ")
            case .folderGroup(let group):
                print("\(indent)◆ \(group.name)")
                printRows(group.folders.map(SidebarRow.folder), indent: indent + "  ")
            }
        }
    }
    printRows(snapshot.rows, indent: "")
    print("")
    fflush(stdout)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { usage() }
arguments.removeFirst()

switch command {
case "pair":
    guard let link = arguments.first, let invitation = PairingInvitation(string: link) else { usage() }
    let name = arguments.dropFirst().first ?? "remote-cli on \(Host.current().localizedName ?? "Mac")"
    let session = Session(host: invitation.host, port: invitation.port, fingerprint: invitation.fingerprint)
    session.onReady = {
        session.send(.pair(PairRequest(code: invitation.code, deviceName: name)))
    }
    session.onMessage = { message in
        guard case .paired(let paired) = message else { return }
        let saved = SavedHost(
            host: invitation.host,
            port: invitation.port,
            fingerprint: invitation.fingerprint,
            token: paired.deviceToken,
            deviceID: paired.deviceID,
            hostName: paired.hostName)
        do {
            try saved.save()
        } catch {
            fail("could not save the token: \(error)")
        }
        print("paired with \(paired.hostName) as \(name)")
        session.finish()
    }
    session.start(timeout: 15)

case "sidebar":
    let watch = arguments.contains("--watch")
    connected(timeout: watch ? nil : 15) { session, _ in
        session.onMessage = { message in
            guard case .sidebar(let snapshot) = message else { return }
            printSidebar(snapshot)
            if !watch { session.finish() }
        }
        session.send(.subscribeSidebar)
    }

case "new":
    guard let target = arguments.first else { usage() }
    connected { session, _ in
        session.onMessage = { message in
            switch message {
            case .sidebar(let snapshot):
                guard let folder = snapshot.folders.first(where: { $0.id == target || $0.name == target }) else {
                    fail("no folder named \(target)")
                }
                session.onMessage = { message in
                    guard case .sessionCreated(let created) = message else { return }
                    print(created.id)
                    session.finish()
                }
                session.send(.newSession(NewSession(folderID: folder.id)))
            default:
                break
            }
        }
        session.send(.subscribeSidebar)
    }

case "tail":
    // Prints the session's output as it comes, raw; snapshots and resizes are noted on
    // stderr. With --seconds N it stops after N seconds.
    guard let id = arguments.first else { usage() }
    let seconds = arguments.firstIndex(of: "--seconds").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil }
    connected(timeout: nil) { session, _ in
        session.onMessage = { message in
            switch message {
            case .sessionOpened(let opened):
                FileHandle.standardError.write(Data("[opened \(opened.columns)x\(opened.rows) stream \(opened.stream)]\n".utf8))
            case .sessionClosed(let closed) where closed.id == id:
                FileHandle.standardError.write(Data("[closed: \(closed.reason.rawValue)]\n".utf8))
                session.finish()
            default:
                break
            }
        }
        session.onFrame = { frame in
            switch frame.kind {
            case .output:
                FileHandle.standardOutput.write(frame.payload)
            case .snapshot:
                // The screen as VT sequences: a terminal shows it as the Mac does.
                guard let snapshot = frame.snapshot else { break }
                FileHandle.standardError.write(Data("[snapshot \(snapshot.columns)x\(snapshot.rows)]\n".utf8))
                FileHandle.standardOutput.write(snapshot.vt)
            case .resize:
                let size = frame.size.map { "\($0.columns)x\($0.rows)" } ?? "?"
                FileHandle.standardError.write(Data("[resize \(size)]\n".utf8))
            case .input, .voiceInput, .voiceOutput:
                break
            }
        }
        session.send(.openSession(SessionRef(id: id)))
        if let seconds {
            session.queue.asyncAfter(deadline: .now() + seconds) { session.finish() }
        }
    }

case "send":
    // Types text into the session and presses Return (unless --no-return).
    guard arguments.count >= 2 else { usage() }
    let id = arguments[0]
    let text = arguments[1]
    let pressReturn = !arguments.contains("--no-return")
    connected { session, _ in
        session.onMessage = { message in
            switch message {
            case .sessionOpened(let opened):
                let bytes = Data((text + (pressReturn ? "\r" : "")).utf8)
                session.socket.send(RemoteFrame(stream: opened.stream, kind: .input, payload: bytes))
                session.queue.asyncAfter(deadline: .now() + 0.3) {
                    session.send(.leaveSession(SessionRef(id: id)))
                    session.queue.asyncAfter(deadline: .now() + 0.2) { session.finish() }
                }
            case .sessionClosed(let closed) where closed.id == id && closed.reason != .left:
                fail("session \(closed.reason.rawValue)")
            default:
                break
            }
        }
        session.send(.openSession(SessionRef(id: id)))
    }

case "close":
    guard let id = arguments.first else { usage() }
    let force = arguments.contains("--force")
    connected { session, _ in
        session.onMessage = { message in
            guard case .sessionClosed(let closed) = message, closed.id == id else { return }
            print(closed.reason.rawValue)
            session.finish()
        }
        session.send(.closeSession(CloseSession(id: id, force: force)))
    }

case "home", "open-folder":
    // A session in the Mac's home folder for devices, or in a folder under it.
    if command == "open-folder", arguments.isEmpty { usage() }
    let request = command == "home" ? NewSession() : NewSession(path: arguments.first)
    connected { session, _ in
        session.onMessage = { message in
            switch message {
            case .sessionCreated(let created):
                print(created.id, created.folderID ?? "(no folder)")
                session.finish()
            case .error(let error):
                fail(error.message)
            default:
                break
            }
        }
        session.send(.newSession(request))
    }

case "folders":
    connected { session, _ in
        session.onMessage = { message in
            switch message {
            case .folders(let listing):
                print("\(listing.displayPath)\(listing.isRepository ? "  (repository)" : "")")
                listing.entries.forEach { print("  \($0.name)\($0.isRepository ? "  (repository)" : "")  \($0.path)") }
                session.finish()
            case .error(let error):
                fail(error.message)
            default:
                break
            }
        }
        session.send(.listFolders(ListFolders(path: arguments.first)))
    }

case "fit":
    // Asks for a grid while tailing the session, so the resize it causes shows; `fit
    // <id> off` gives the Mac its size back.
    guard let id = arguments.first, arguments.count >= 2 else { usage() }
    let columns = UInt16(arguments[1])
    let rows = arguments.count >= 3 ? UInt16(arguments[2]) : nil
    connected { session, _ in
        session.onMessage = { message in
            guard case .sessionOpened(let opened) = message, opened.id == id else { return }
            print("opened \(opened.columns)x\(opened.rows)")
            session.send(.fitSession(FitSession(id: id, columns: columns, rows: rows)))
        }
        session.onFrame = { frame in
            if let size = frame.size {
                print("resize \(size.columns)x\(size.rows)")
                session.finish()
            }
        }
        session.send(.openSession(SessionRef(id: id)))
    }

default:
    usage()
}

dispatchMain()
