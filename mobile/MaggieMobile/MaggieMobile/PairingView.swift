import MaggieRemote
import SwiftUI
import VisionKit

/// Pairs with a Mac: scan the QR code from Settings › Mobile, or paste its link.
struct PairingView: View {
    @EnvironmentObject private var hosts: HostStore
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var push: PushNotifications
    @Environment(\.dismiss) private var dismiss

    @State var invitation: PairingInvitation?
    @State private var link = ""
    @State private var deviceName = UIDevice.current.name
    @State private var pairing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let invitation {
                    Section("Mac") {
                        LabeledContent("Name", value: invitation.name ?? invitation.host)
                        LabeledContent("Address", value: "\(invitation.host):\(invitation.port)")
                        LabeledContent("Code", value: invitation.code)
                    }
                } else {
                    if QRScanner.isAvailable {
                        Section {
                            QRScanner { scanned in
                                if let found = PairingInvitation(string: scanned) { invitation = found }
                            }
                            .frame(height: 280)
                            .listRowInsets(EdgeInsets())
                        } footer: {
                            Text("Point the camera at the QR code in Settings › Mobile on your Mac.")
                        }
                    }
                    Section {
                        TextField("maggie://pair?…", text: $link, axis: .vertical)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.footnote.monospaced())
                            .accessibilityIdentifier("pairing-link")
                            .onChange(of: link) { _, value in
                                if let found = PairingInvitation(string: value) { invitation = found }
                            }
                    } header: {
                        Text("Or paste the link")
                    } footer: {
                        Text("On the Mac, Copy Link under the QR code.")
                    }
                }

                Section("This device") {
                    TextField("Name", text: $deviceName)
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if pairing {
                        ProgressView()
                    } else {
                        Button("Pair", action: pair)
                            .disabled(invitation == nil)
                            .accessibilityIdentifier("pair")
                    }
                }
            }
        }
    }

    private func pair() {
        guard let invitation else { return }
        pairing = true
        error = nil
        Task {
            do {
                let host = try await RemoteClient.pair(invitation, deviceName: deviceName)
                hosts.add(host)
                client.connect(to: host)
                // Now that there is a Mac to hear from, ask to show its notifications.
                push.requestPermission()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            pairing = false
        }
    }
}

/// The camera, reading QR codes, where the device has one that can.
struct QRScanner: UIViewControllerRepresentable {
    var found: (String) -> Void

    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(found: found)
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void

        init(found: @escaping (String) -> Void) {
            self.found = found
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let value = barcode.payloadStringValue { found(value) }
            }
        }
    }
}
