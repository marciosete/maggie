import MaggieRemote
import SwiftUI

/// The toolbar's way into the voice: lit while the voice is on.
struct VoiceButton: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var voice: VoiceHandset
    @Binding var showing: Bool

    var body: some View {
        Button {
            showing = true
        } label: {
            Label("Voice", systemImage: voice.isOn ? "waveform.circle.fill" : "waveform")
                .symbolEffect(.variableColor.iterative, isActive: voice.isHandset && !voice.isMuted)
        }
        .tint(voice.isOn ? .accentColor : nil)
        .disabled(!client.isConnected || !voice.available)
        .accessibilityIdentifier("voice")
        .accessibilityLabel(voice.isOn ? "Voice, on" : "Voice")
    }
}

/// Talking to Maggie from here: what the voice is doing, what was said, and the
/// microphone's whereabouts.
struct VoiceView: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var voice: VoiceHandset
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VoiceStatusHeader()
                Divider()
                VoiceTranscript(turns: voice.turns)
                Divider()
                VoiceControls()
            }
            .navigationTitle("Voice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// One line on what the voice is doing, whose microphone it has, and what it has cost.
struct VoiceStatusHeader: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var voice: VoiceHandset

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(voice.isOn ? Color.accentColor : Color.secondary)
                .symbolEffect(.variableColor.iterative, isActive: voice.state?.userSpeaking == true || voice.playing)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(VoiceHandset.statusText(for: voice.state, connected: client.isConnected, available: voice.available))
                    .font(.headline)
                    .accessibilityIdentifier("voice-status")
                if let state = voice.state, VoiceHandset.isOn(state) {
                    Text(details(state))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = voice.audioError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            Spacer()
        }
        .padding()
    }

    private var symbol: String {
        guard let state = voice.state, VoiceHandset.isOn(state) else { return "waveform.slash" }
        if state.muted { return "mic.slash" }
        if voice.playing || state.assistantSpeaking { return "speaker.wave.2" }
        return voice.isHandset ? "mic.fill" : "waveform"
    }

    private func details(_ state: VoiceState) -> String {
        let handset = state.isHandset ? "this \(UIDevice.current.model)" : state.handsetName
        let minutes = Int(state.billedSeconds / 60)
        return "Microphone: \(handset) · \(minutes) min so far"
    }
}

/// What was said, newest at the bottom, kept in view as it grows.
struct VoiceTranscript: View {
    let turns: [VoiceTurnMessage]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if turns.isEmpty {
                        Text("Say what you want done: ask what a session is doing, open one in a folder, or tell one what to do next. Maggie answers out loud and writes it here.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(turns) { turn in
                        VoiceTurnRow(turn: turn).id(turn.id)
                    }
                }
                .padding()
            }
            .onChange(of: turns.last?.id) { _, last in
                guard let last else { return }
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onAppear {
                if let last = turns.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

struct VoiceTurnRow: View {
    let turn: VoiceTurnMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(speaker)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            Text(turn.text)
                .font(turn.role == .tool ? .caption : .body)
                .foregroundStyle(turn.role == .tool ? .secondary : .primary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var speaker: String {
        switch turn.role {
        case .user: return "You"
        case .assistant: return "Maggie"
        case .notice: return "Maggie, about a session"
        case .tool: return "Did"
        }
    }

    private var color: Color {
        switch turn.role {
        case .user: return .secondary
        case .assistant: return .accentColor
        case .notice: return .orange
        case .tool: return .secondary
        }
    }
}

/// Where the microphone is, and the ways to move or stop it.
struct VoiceControls: View {
    @EnvironmentObject private var client: RemoteClient
    @EnvironmentObject private var voice: VoiceHandset

    private var ready: Bool { client.isConnected && voice.available }
    private var device: String { UIDevice.current.model }

    var body: some View {
        VStack(spacing: 10) {
            if voice.isHandset {
                HStack(spacing: 10) {
                    Button {
                        voice.setMuted(!voice.isMuted)
                    } label: {
                        Label(voice.isMuted ? "Unmute" : "Mute", systemImage: voice.isMuted ? "mic.slash.fill" : "mic.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(voice.isMuted ? .orange : nil)
                    .accessibilityIdentifier("voice-mute")
                    Button {
                        voice.handBackToMac()
                    } label: {
                        Label("Use the Mac", systemImage: "macbook")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("voice-hand-back")
                }
                Button(role: .destructive) {
                    voice.hangUp()
                } label: {
                    Label("Hang Up", systemImage: "phone.down.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("voice-hang-up")
            } else {
                Button {
                    voice.talkHere()
                } label: {
                    Label(talkTitle, systemImage: "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready)
                .accessibilityIdentifier("voice-talk-here")
                if voice.isOn {
                    Button(role: .destructive) {
                        voice.hangUp()
                    } label: {
                        Label("Hang Up", systemImage: "phone.down.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("voice-hang-up")
                }
            }
            Text(footer)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .controlSize(.large)
        .padding()
    }

    private var talkTitle: String {
        guard let state = voice.state else { return "Talk from this \(device)" }
        switch state.phase {
        case .paused: return "Wake up and talk from this \(device)"
        case .live, .connecting: return "Take the microphone on this \(device)"
        case .off, .failed: return "Talk from this \(device)"
        }
    }

    private var footer: String {
        if voice.isHandset {
            return "The Mac keeps the conversation and its memory; this \(device) is its microphone and speaker. It plays out loud, or in the earpiece held to your ear, and keeps listening with the screen locked."
        }
        return "Taking the microphone here starts Maggie's voice on the Mac if it is off."
    }
}
