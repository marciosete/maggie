import Foundation
import MaggieRemote
import Testing
@testable import Maggie

struct SidebarModelTests {
    static let snapshot = SidebarSnapshot(rows: [
        .session(SidebarSession(id: "s1", title: "Fix the build", light: .working)),
        .group(SidebarGroup(id: "g1", name: "Reviews", collapsed: true, sessions: [
            SidebarSession(id: "s2", title: "Review auth", light: .waiting),
            SidebarSession(id: "s3", title: "Docs", light: .clean),
        ])),
        .folder(SidebarFolder(id: "f1", name: "ghostty", path: "/p/ghostty", abbreviatedPath: "~/ghostty", hasGit: true, rows: [
            .session(SidebarSession(id: "s4", title: "Mobile plan", light: .pending)),
        ])),
        .folder(SidebarFolder(id: "f2", name: "notes", path: "/p/notes", abbreviatedPath: "~/notes", hasGit: false)),
        .folderGroup(SidebarFolderGroup(id: "fg", name: "Work", collapsed: true, folders: [
            SidebarFolder(id: "f3", name: "api", path: "/p/api", abbreviatedPath: "~/api", hasGit: true, rows: [
                .session(SidebarSession(id: "s5", title: "Rate limits", light: .unlanded)),
            ]),
        ])),
    ])

    @Test func theTreeKeepsTheMacsOrderAndCollapse() {
        let nodes = SidebarNode.nodes(for: Self.snapshot)
        #expect(nodes.map(\.id) == ["session-s1", "group-g1", "folder-f1", "folder-f2", "folders-fg"])
        #expect(nodes[1].expanded == false)
        #expect(nodes[2].expanded == true)
        #expect(nodes[1].children?.map(\.id) == ["session-s2", "session-s3"])
        #expect(nodes[3].children?.isEmpty == true)
        #expect(nodes[4].children?.first?.children?.first?.session?.title == "Rate limits")
    }

    @Test func collapsedContainersShowTheMostUrgentLight() {
        let nodes = SidebarNode.nodes(for: Self.snapshot)
        #expect(nodes[1].light == .waiting)
        #expect(nodes[2].light == .pending)
        #expect(nodes[3].light == nil)
        #expect(nodes[4].light == .unlanded)
    }

    @Test func searchKeepsMatchesAndOpensTheirContainers() {
        let nodes = SidebarNode.nodes(for: Self.snapshot, query: "  review ")
        #expect(nodes.map(\.id) == ["group-g1"])
        #expect(nodes[0].expanded)
        #expect(nodes[0].children?.map(\.id) == ["session-s2"])

        let nested = SidebarNode.nodes(for: Self.snapshot, query: "rate")
        #expect(nested.map(\.id) == ["folders-fg"])
        #expect(nested[0].children?.map(\.id) == ["folder-f3"])

        #expect(SidebarNode.nodes(for: Self.snapshot, query: "nothing like it").isEmpty)
    }

    @Test func aWindowShowsOnlyItsOwnRows() {
        let snapshot = SidebarSnapshot(rows: Self.snapshot.rows, windows: [
            SidebarWindow(id: "w1", name: "Work", title: "Work", rows: Array(Self.snapshot.rows.prefix(2))),
            SidebarWindow(id: "w2", title: "Mobile plan", rows: Array(Self.snapshot.rows.dropFirst(2))),
        ])
        #expect(SidebarNode.nodes(for: snapshot, window: "w1").map(\.id) == ["session-s1", "group-g1"])
        #expect(SidebarNode.nodes(for: snapshot, window: "w2", query: "fix").isEmpty)
        #expect(snapshot.sessions(in: "w2").map(\.id) == ["s4", "s5"])
        #expect(snapshot.folders(in: "w2").map(\.id) == ["f1", "f2", "f3"])
        #expect(snapshot.folders(in: "w1").isEmpty)

        // All of them, or a window the Mac closed, shows every window's rows.
        #expect(SidebarNode.nodes(for: snapshot).count == 5)
        #expect(SidebarNode.nodes(for: snapshot, window: "gone").count == 5)
        #expect(snapshot.shownWindow("gone") == nil)
    }

    @Test func lightColorsMatchTheMac() {
        #expect(SessionLight.working.color == .blue)
        #expect(SessionLight.waiting.color == .red)
        #expect(SessionLight.pending.color == .yellow)
        #expect(SessionLight.unlanded.color == .teal)
        #expect(SessionLight.clean.color == .green)
    }
}

struct BackoffTests {
    @Test func doublesUpToThirtySeconds() {
        var backoff = Backoff()
        let delays = (0..<8).map { _ in backoff.next(jitter: 1) }
        #expect(delays == [1, 2, 4, 8, 16, 30, 30, 30])
        backoff.reset()
        #expect(backoff.next(jitter: 1) == 1)
    }

    @Test func jitterStaysClose() {
        var backoff = Backoff()
        for _ in 0..<20 {
            let attempt = backoff.attempt
            let delay = backoff.next()
            let base = min(Backoff.maximum, pow(2, Double(attempt)))
            #expect(delay >= base * 0.9 && delay <= base * 1.1)
        }
    }
}

@MainActor
struct HostStoreTests {
    static func host(_ id: String) -> PairedHost {
        PairedHost(
            id: id,
            name: "Mac \(id)",
            host: "mac-\(id).tail.ts.net",
            port: 7788,
            fingerprint: CertificateFingerprint(certificate: Data(id.utf8)),
            token: "token-\(id)",
            deviceID: id)
    }

    @Test func hostsAreKeptAndTheNewestIsSelected() {
        let storage = MemoryHostStorage()
        let store = HostStore(storage: storage)
        store.add(Self.host("a"))
        store.add(Self.host("b"))
        #expect(store.selected?.id == "b")
        #expect(storage.hosts.map(\.id) == ["a", "b"])

        store.rename("a", to: "Studio")
        #expect(HostStore(storage: storage).hosts.first?.name == "Studio")

        store.remove("b")
        #expect(store.selected?.id == "a")
        #expect(storage.hosts.map(\.id) == ["a"])
    }

    @Test func eachMacKeepsTheWindowItShows() {
        let store = HostStore(storage: MemoryHostStorage())
        store.add(Self.host("window-a"))
        store.add(Self.host("window-b"))
        defer {
            store.remove("window-a")
            store.remove("window-b")
        }
        store.showWindow("w1")
        #expect(store.windowID == "w1")
        store.selectedID = "window-a"
        #expect(store.windowID == nil)
        store.selectedID = "window-b"
        #expect(HostStore(storage: MemoryHostStorage([Self.host("window-b")])).windowID == "w1")

        // A session in another window brings that window up; all windows hold it already.
        let snapshot = SidebarSnapshot(rows: [], windows: [
            SidebarWindow(id: "w1", title: "Work", rows: [.session(SidebarSession(id: "s1", title: "a"))]),
            SidebarWindow(id: "w2", title: "Home", rows: [.session(SidebarSession(id: "s2", title: "b"))]),
        ])
        store.reveal("s2", in: snapshot)
        #expect(store.windowID == "w2")
        store.showWindow(nil)
        store.reveal("s1", in: snapshot)
        #expect(store.windowID == nil)
    }

    @Test func pairingAgainReplacesTheHost() {
        let store = HostStore(storage: MemoryHostStorage())
        store.add(Self.host("a"))
        var again = Self.host("a")
        again.token = "fresh"
        store.add(again)
        #expect(store.hosts.count == 1)
        #expect(store.hosts.first?.token == "fresh")
    }
}

struct PinningTests {
    @Test func aWrongFingerprintIsRejected() throws {
        var error: Unmanaged<CFError>?
        let key = try #require(SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
        ] as CFDictionary, &error))
        let der = try SelfSignedCertificate.make(privateKey: key, commonName: "Mac")
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        var trust: SecTrust?
        SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust)
        let secTrust = try #require(trust)
        let presented = try #require(sec_trust_create(secTrust))

        #expect(RemoteTLS.isPinned(presented, to: CertificateFingerprint(certificate: der)))
        #expect(!RemoteTLS.isPinned(presented, to: CertificateFingerprint(certificate: Data("another Mac".utf8))))
    }

    @Test func pairingLinksOpenTheApp() {
        let url = URL(string: "maggie://pair?host=mac&port=7788&fp=\(String(repeating: "ab", count: 32))&code=123456")!
        #expect(PairingInvitation(url: url)?.code == "123456")
    }
}
