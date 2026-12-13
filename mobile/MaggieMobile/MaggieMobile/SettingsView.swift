import MaggieRemote
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var hosts: HostStore
    @EnvironmentObject private var client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    @AppStorage("TerminalFontSize") private var fontSize = 13.0
    @AppStorage("OpenSessionsIn") private var openIn = OpenSessionsIn.device
    @AppStorage("PredictiveTyping") private var predictiveTyping = PredictiveTyping.auto
    @State private var pairing = false
    @State private var renaming: PairedHost?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Terminal") {
                    Stepper(value: $fontSize, in: 8...24, step: 1) {
                        LabeledContent("Font Size", value: "\(Int(fontSize)) pt")
                    }
                    Picker("Open Sessions In", selection: $openIn) {
                        ForEach(OpenSessionsIn.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section {
                    Picker("Predictive Typing", selection: $predictiveTyping) {
                        ForEach(PredictiveTyping.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("Shows what you type before the Mac echoes it, underlined, so typing feels local on a slow link. Auto turns it on when the round trip passes 60 ms.")
                }

                Section {
                    ForEach(hosts.hosts) { host in
                        Button {
                            hosts.selectedID = host.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(host.name).foregroundStyle(.primary)
                                    Text("\(host.host):\(host.port)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if host.id == hosts.selected?.id { Image(systemName: "checkmark") }
                            }
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { hosts.remove(host.id) }
                            Button("Rename") {
                                newName = host.name
                                renaming = host
                            }
                        }
                    }
                    Button("Pair Another Mac…") { pairing = true }
                } header: {
                    Text("Macs")
                } footer: {
                    Text("Swipe a Mac to rename or remove it. Removing it here doesn't remove this device from the Mac; do that in its Settings › Mobile.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                    LabeledContent("Protocol", value: "\(RemoteProtocol.version)")
                    if let version = client.hostVersion {
                        LabeledContent("Mac Protocol", value: "\(version)")
                    }
                    if let roundTrip = client.roundTrip {
                        LabeledContent("Round Trip", value: "\(Int(roundTrip * 1000)) ms")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $pairing) { PairingView(invitation: nil) }
            .alert("Rename Mac", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Rename") {
                    if let renaming { hosts.rename(renaming.id, to: newName) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}
