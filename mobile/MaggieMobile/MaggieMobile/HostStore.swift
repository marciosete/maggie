import Foundation
import MaggieRemote
import Security

/// A Mac this device paired with: where to reach it, the certificate to trust, and the
/// token to say hello with.
struct PairedHost: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var host: String
    var port: UInt16
    var fingerprint: CertificateFingerprint
    var token: String
    var deviceID: String
}

/// Where hosts are kept. The keychain on a device; memory in tests.
protocol HostStorage {
    func load() -> [PairedHost]
    func save(_ hosts: [PairedHost])
}

/// The paired Macs, in the order they were paired. The first is used unless the user
/// picks another.
@MainActor
final class HostStore: ObservableObject {
    @Published private(set) var hosts: [PairedHost]
    @Published var selectedID: String? {
        didSet { UserDefaults.standard.set(selectedID, forKey: Self.selectedKey) }
    }

    /// The Mac window each host's sidebar shows, by host id (see `SidebarWindow.id`);
    /// none for all of them.
    @Published private(set) var windowIDs: [String: String] {
        didSet { UserDefaults.standard.set(windowIDs, forKey: Self.windowsKey) }
    }

    private let storage: HostStorage
    private static let selectedKey = "SelectedHost"
    private static let windowsKey = "SidebarWindows"

    init(storage: HostStorage = KeychainHostStorage()) {
        self.storage = storage
        hosts = storage.load()
        selectedID = UserDefaults.standard.string(forKey: Self.selectedKey)
        windowIDs = UserDefaults.standard.dictionary(forKey: Self.windowsKey) as? [String: String] ?? [:]
    }

    var selected: PairedHost? {
        hosts.first { $0.id == selectedID } ?? hosts.first
    }

    /// The window the selected Mac's sidebar shows; none for all of them.
    var windowID: String? {
        selected.flatMap { windowIDs[$0.id] }
    }

    /// Shows one of the selected Mac's windows in the sidebar, or with nil, all of them.
    func showWindow(_ id: String?) {
        guard let host = selected?.id, windowIDs[host] != id else { return }
        windowIDs[host] = id
    }

    /// Makes sure the sidebar shows the session: if the window shown doesn't hold it,
    /// the window that does is shown instead.
    func reveal(_ sessionID: String, in snapshot: SidebarSnapshot?) {
        guard let snapshot, let shown = windowID.flatMap(snapshot.window(id:)),
              !shown.sessions.contains(where: { $0.id == sessionID }) else { return }
        showWindow(snapshot.windows.first { $0.sessions.contains { $0.id == sessionID } }?.id)
    }

    func add(_ host: PairedHost) {
        hosts.removeAll { $0.id == host.id }
        hosts.append(host)
        selectedID = host.id
        storage.save(hosts)
    }

    func rename(_ id: String, to name: String) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[index].name = name
        storage.save(hosts)
    }

    func remove(_ id: String) {
        hosts.removeAll { $0.id == id }
        windowIDs[id] = nil
        if selectedID == id { selectedID = hosts.first?.id }
        storage.save(hosts)
    }
}

/// The hosts as one keychain item, readable only while the device is unlocked.
struct KeychainHostStorage: HostStorage {
    var service = "com.marciosete.maggie.mobile.hosts"
    private let account = "hosts"

    func load() -> [PairedHost] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
        ] as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return [] }
        return (try? RemoteCoding.decode([PairedHost].self, from: data)) ?? []
    }

    func save(_ hosts: [PairedHost]) {
        guard let data = try? RemoteCoding.encode(hosts) else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}

/// For tests and previews.
final class MemoryHostStorage: HostStorage {
    var hosts: [PairedHost]

    init(_ hosts: [PairedHost] = []) {
        self.hosts = hosts
    }

    func load() -> [PairedHost] { hosts }
    func save(_ hosts: [PairedHost]) { self.hosts = hosts }
}
