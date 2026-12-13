import AVFoundation
import Combine
import Foundation
import MaggieRemote
import OSLog
import UIKit

/// Maggie's voice from this device. The Mac keeps the one conversation, its memory and
/// its tools; this device is the handset: its microphone goes to the Mac as frames, and
/// the voice's speech comes back the same way. Captions and the voice's state come as
/// messages while subscribed, handset or not.
@MainActor
final class VoiceHandset: ObservableObject {
    /// What the Mac last said the voice is doing; nil until it answered, or while the
    /// connection is down.
    @Published private(set) var state: VoiceState?

    /// What was said, as the Mac settles it. Kept to the last `maxTurns`.
    @Published private(set) var turns: [VoiceTurnMessage] = []

    /// Why the microphone or speaker here couldn't be used.
    @Published private(set) var audioError: String?

    /// Speech from the Mac is playing here.
    @Published private(set) var playing = false

    static let maxTurns = 200

    /// How long after the last speech frame what is held back plays anyway: the Mac
    /// doesn't say when an utterance ends, and a short one must not wait for a prebuffer
    /// that never fills.
    static let flushAfter: TimeInterval = 0.25

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "maggie", category: "VoiceHandset")

    private weak var client: RemoteClient?
    private var audio: VoiceHandsetAudio?
    private var flush: Task<Void, Never>?

    /// This device was the handset when the connection dropped: take the microphone
    /// back on the next welcome.
    private var wantsHandset = false

    func attach(to client: RemoteClient) {
        self.client = client
        client.voice = self
    }

    /// The connected Mac can talk.
    var available: Bool { client?.capabilities.contains(RemoteCapability.voice) ?? false }

    /// The voice is on: talking, starting, or paused for quiet.
    var isOn: Bool { Self.isOn(state) }

    var isHandset: Bool { state?.isHandset ?? false }
    var isMuted: Bool { state?.muted ?? false }

    static func isOn(_ state: VoiceState?) -> Bool {
        guard let state else { return false }
        switch state.phase {
        case .connecting, .live, .paused: return true
        case .off, .failed: return false
        }
    }

    /// The microphone here is open: frames are flowing to the Mac.
    var capturing: Bool { audio != nil }

    // MARK: From the connection

    /// A new connection was welcomed: follow the voice, and take the microphone back if
    /// this device had it.
    func welcomed() {
        guard let client, client.capabilities.contains(RemoteCapability.voice) else {
            state = nil
            return
        }
        client.send(.subscribeVoice)
        if wantsHandset { talkHere() }
    }

    /// The connection dropped: the Mac's microphone takes over there, and nothing plays
    /// here until the voice is taken again.
    func connectionLost() {
        wantsHandset = wantsHandset || capturing
        stopAudio()
        state = nil
    }

    func received(_ message: HostMessage) {
        switch message {
        case .voiceState(let next):
            let previous = state
            state = next
            apply(next, after: previous)
        case .voiceTurn(let turn):
            if let index = turns.firstIndex(where: { $0.id == turn.id }) {
                turns[index] = turn
            } else {
                turns.append(turn)
                if turns.count > Self.maxTurns { turns.removeFirst(turns.count - Self.maxTurns) }
            }
        default:
            break
        }
    }

    /// A voice frame: speech to play here.
    func received(_ frame: RemoteFrame) {
        guard frame.stream == RemoteProtocol.voiceStream, frame.kind == .voiceOutput, let audio else { return }
        audio.play(frame.payload)
        flush?.cancel()
        flush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.flushAfter))
            guard !Task.isCancelled else { return }
            self?.audio?.flush()
        }
    }

    private func apply(_ state: VoiceState, after previous: VoiceState?) {
        if state.isHandset, Self.isOn(state) {
            if audio == nil { startAudio() }
        } else if audio != nil {
            // The Mac or another device took the microphone, or the voice ended.
            stopAudio()
            wantsHandset = false
        }
        audio?.isMuted = state.muted
        // The user interrupted: what was still to play is stale.
        if state.userSpeaking, !(previous?.userSpeaking ?? false) { audio?.stopPlayback() }
        if state.phase == .off || state.phase == .failed { wantsHandset = false }
    }

    // MARK: Actions

    /// Makes this device the handset, starting the voice if it is off and waking it if
    /// it is paused. Asks for the microphone the first time.
    func talkHere() {
        guard let client, client.isConnected, available else { return }
        audioError = nil
        wantsHandset = true
        Task { [weak self] in
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard let self else { return }
            guard allowed else {
                self.audioError = "Allow Maggie to use the microphone in Settings › Privacy & Security › Microphone."
                self.wantsHandset = false
                return
            }
            if self.audio == nil { self.startAudio() }
            guard self.audio != nil, let client = self.client else { return }
            client.send(.startVoice(StartVoice(deviceName: client.deviceName)))
        }
    }

    /// The Mac's own microphone and speaker take over; the voice goes on.
    func handBackToMac() {
        wantsHandset = false
        stopAudio()
        client?.send(.stopVoice(StopVoice(endsVoice: false)))
    }

    /// Ends the voice, wherever its microphone was.
    func hangUp() {
        wantsHandset = false
        stopAudio()
        client?.send(.stopVoice(StopVoice(endsVoice: true)))
    }

    func setMuted(_ muted: Bool) {
        audio?.isMuted = muted
        state?.muted = muted
        client?.send(.muteVoice(MuteVoice(muted: muted)))
    }

    // MARK: Audio

    private func startAudio() {
        let audio = VoiceHandsetAudio()
        audio.onPlayingChanged = { [weak self] playing in self?.playing = playing }
        audio.onFailure = { [weak self] message in
            guard let self else { return }
            Self.logger.error("audio stopped: \(message, privacy: .public)")
            self.audioError = message
            self.handBackToMac()
        }
        do {
            try audio.start { [weak self] chunk in
                // Off the audio thread; the socket is driven from the main one.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.client?.send(RemoteFrame(stream: RemoteProtocol.voiceStream, kind: .voiceInput, payload: chunk))
                    }
                }
            }
        } catch {
            Self.logger.error("audio couldn't start: \(String(describing: error), privacy: .public)")
            audioError = "The microphone couldn't start: \(error.localizedDescription)"
            wantsHandset = false
            return
        }
        audio.isMuted = state?.muted ?? false
        self.audio = audio
    }

    private func stopAudio() {
        flush?.cancel()
        flush = nil
        audio?.stop()
        audio = nil
        playing = false
    }

    // MARK: Words

    /// One line on what the voice is doing, for the sheet and the button.
    static func statusText(for state: VoiceState?, connected: Bool, available: Bool) -> String {
        guard connected else { return "Not connected to the Mac" }
        guard available else { return "This Mac's Maggie can't talk yet; update it" }
        guard let state else { return "Asking the Mac…" }
        switch state.phase {
        case .off: return "Voice is off"
        case .connecting: return "Starting…"
        case .failed: return state.error ?? "The voice failed"
        case .paused: return "Paused while you were quiet"
        case .live:
            if state.muted { return "Muted" }
            if state.userSpeaking { return "Hearing you…" }
            if let tool = state.workingOn { return "Working: \(Self.words(tool))" }
            if state.assistantSpeaking { return "Speaking" }
            return "Listening"
        }
    }

    /// A tool's name as words: `tell_session` → "tell session".
    static func words(_ tool: String) -> String {
        tool.replacingOccurrences(of: "_", with: " ")
    }
}

// MARK: - Audio engine

/// The device's microphone and speaker on one audio engine, in the session's voice-chat
/// mode with Apple's voice processing on, so iOS cancels what the speaker plays from what
/// the microphone hears, and turns the rest of the device down as little as it can. The
/// microphone comes out as the Mac wants it, 24 kHz mono 16-bit PCM a tenth of a second
/// at a time, off the main thread; speech goes in as the same PCM and plays as it
/// arrives, the start of each utterance held back a little against the network.
final class VoiceHandsetAudio: @unchecked Sendable {
    enum Failure: LocalizedError {
        case noInput
        case noConverter

        var errorDescription: String? {
            switch self {
            case .noInput: return "no microphone"
            case .noConverter: return "the audio format can't be converted"
            }
        }
    }

    static let sampleRate = Double(RemoteProtocol.voiceSampleRate)

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "maggie", category: "VoiceHandsetAudio")

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var onChunk: (@Sendable (Data) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var attached = false

    /// Only under `lock`.
    private var chunker = VoiceChunker()
    private var prebuffer = VoicePrebuffer()
    private var queued = 0
    private var playGeneration = 0
    private var isPlaying = false

    /// Muted, the microphone sends silence of the same length, so the voice's clock
    /// keeps running and nothing said here leaves the device.
    var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }

    private var muted = false

    /// Called on the main thread when speech starts or stops playing.
    var onPlayingChanged: (@MainActor (Bool) -> Void)?

    /// Called on the main thread when the engine stopped and couldn't be started again.
    var onFailure: (@MainActor (String) -> Void)?

    /// Starts both ways, calling `onChunk` off the main thread with each chunk of
    /// microphone audio.
    func start(onChunk: @escaping @Sendable (Data) -> Void) throws {
        self.onChunk = onChunk
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP])
        try session.setPreferredSampleRate(Self.sampleRate)
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        applyOutputRoute()
        // Held to the ear, the phone switches to its earpiece, as a call does.
        UIDevice.current.isProximityMonitoringEnabled = true
        observe()
        try startEngine()
    }

    /// Where speech plays: the loudspeaker, so the phone can be heard on a desk, or the
    /// earpiece while it is held to the ear. Headphones, a headset or a car are left as
    /// they are.
    static func outputOverride(for outputs: [AVAudioSession.Port], nearFace: Bool) -> AVAudioSession.PortOverride? {
        guard !outputs.isEmpty, outputs.allSatisfy({ $0 == .builtInReceiver || $0 == .builtInSpeaker }) else { return nil }
        return nearFace ? AVAudioSession.PortOverride.none : .speaker
    }

    private func applyOutputRoute() {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map(\.portType)
        guard let override = Self.outputOverride(for: outputs, nearFace: UIDevice.current.proximityState) else { return }
        do {
            try session.overrideOutputAudioPort(override)
        } catch {
            Self.logger.warning("couldn't route the output: \(String(describing: error), privacy: .public)")
        }
    }

    private func startEngine() throws {
        let input = engine.inputNode
        if !input.isVoiceProcessingEnabled {
            do {
                try input.setVoiceProcessingEnabled(true)
            } catch {
                Self.logger.warning("voice processing unavailable: \(String(describing: error), privacy: .public)")
            }
        }
        if input.isVoiceProcessingEnabled {
            input.voiceProcessingOtherAudioDuckingConfiguration = Self.duckingConfiguration
        }
        let hardware = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw Failure.noInput }
        guard let converter = AVAudioConverter(from: hardware, to: format) else { throw Failure.noConverter }
        if !attached {
            engine.attach(player)
            attached = true
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        Self.logger.info("microphone \(hardware.sampleRate)Hz x\(hardware.channelCount)")
        input.installTap(onBus: 0, bufferSize: 1024, format: hardware) { [weak self] buffer, _ in
            self?.convert(buffer, with: converter)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        player.play()
    }

    /// How far voice processing may turn the rest of the device's sound down during a
    /// call: as little as Apple allows. Its default is tuned for a phone call, and the
    /// whole iPad went quiet for as long as the voice was on, as the Mac did (v0.28).
    static var duckingConfiguration: AVAudioVoiceProcessingOtherAudioDuckingConfiguration {
        AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
    }

    /// Voice processing is on, so the speaker is cancelled from the microphone.
    var isVoiceProcessing: Bool { engine.inputNode.isVoiceProcessingEnabled }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        UIDevice.current.isProximityMonitoringEnabled = false
        stopEngine()
        // Nothing of the call's voice processing outlives it.
        if engine.inputNode.isVoiceProcessingEnabled {
            do {
                try engine.inputNode.setVoiceProcessingEnabled(false)
            } catch {
                Self.logger.warning("couldn't switch voice processing off: \(String(describing: error), privacy: .public)")
            }
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func stopEngine() {
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        lock.lock()
        chunker = VoiceChunker()
        prebuffer = VoicePrebuffer()
        queued = 0
        playGeneration += 1
        lock.unlock()
        setPlaying(false)
    }

    /// Starts the engine again after an interruption or a change of route, with the
    /// formats the hardware has now.
    private func restart() {
        stopEngine()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            applyOutputRoute()
            try startEngine()
        } catch {
            Self.logger.warning("couldn't restart: \(String(describing: error), privacy: .public)")
            let message = "The microphone stopped: \(error.localizedDescription)"
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onFailure?(message) } }
        }
    }

    /// A call or another app's audio pauses the voice; the engine comes back after. A
    /// headset plugged in or taken out, or the hardware's own change, needs the engine
    /// started again on the new formats.
    private func observe() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                self.engine.pause()
            case .ended:
                self.restart()
            @unknown default:
                break
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            guard let self, let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .routeConfigurationChange:
                self.restart()
            default:
                break
            }
        })
        observers.append(center.addObserver(forName: UIDevice.proximityStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyOutputRoute()
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restart()
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            self?.restart()
        })
    }

    // MARK: Microphone

    private func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if let error {
            Self.logger.warning("conversion failed: \(String(describing: error), privacy: .public)")
            return
        }
        guard output.frameLength > 0, let channel = output.floatChannelData?[0] else { return }
        let samples = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
        lock.lock()
        let pcm = muted ? Data(count: samples.count * 2) : VoicePCM.pcm16(from: samples)
        let chunks = chunker.append(pcm)
        lock.unlock()
        guard let onChunk else { return }
        for chunk in chunks { onChunk(chunk) }
    }

    // MARK: Speaker

    /// Plays `pcm` after what is already playing. The first of an utterance waits for a
    /// little more to arrive, so playback keeps ahead of the network.
    func play(_ pcm: Data) {
        guard engine.isRunning, !pcm.isEmpty else { return }
        lock.lock()
        let ready = prebuffer.offer(pcm, playing: queued > 0)
        lock.unlock()
        if let ready { schedule(ready) }
    }

    /// What is held back plays now: the utterance ended before the prebuffer filled.
    func flush() {
        lock.lock()
        let ready = prebuffer.flush()
        lock.unlock()
        if let ready { schedule(ready) }
    }

    private func schedule(_ pcm: Data) {
        guard let buffer = VoicePCM.buffer(from: pcm, format: format) else { return }
        lock.lock()
        queued += 1
        let generation = playGeneration
        lock.unlock()
        setPlaying(true)
        if !player.isPlaying { player.play() }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let current = generation == self.playGeneration
            if current { self.queued -= 1 }
            let done = current && self.queued <= 0
            if done { self.queued = 0 }
            self.lock.unlock()
            if done { self.setPlaying(false) }
        }
    }

    /// Drops what hasn't played yet.
    func stopPlayback() {
        lock.lock()
        playGeneration += 1
        queued = 0
        prebuffer = VoicePrebuffer()
        lock.unlock()
        player.stop()
        if engine.isRunning { player.play() }
        setPlaying(false)
    }

    private func setPlaying(_ playing: Bool) {
        lock.lock()
        let changed = isPlaying != playing
        isPlaying = playing
        lock.unlock()
        guard changed, let onPlayingChanged else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { onPlayingChanged(playing) } }
    }
}

// MARK: - PCM

/// The voice's audio: 16-bit little-endian mono PCM at `RemoteProtocol.voiceSampleRate`.
enum VoicePCM {
    /// Audio goes to the Mac in chunks of this many bytes: a tenth of a second.
    static let chunkBytes = RemoteProtocol.voiceSampleRate / 10 * 2

    /// `samples`, floats in -1...1, as little-endian 16-bit PCM.
    static func pcm16(from samples: UnsafeBufferPointer<Float>) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            for (i, sample) in samples.enumerated() {
                let clamped = max(-1, min(1, sample))
                let value = Int16(clamped < 0 ? clamped * 0x8000 : clamped * 0x7FFF)
                raw.storeBytes(of: value.littleEndian, toByteOffset: i * 2, as: Int16.self)
            }
        }
        return data
    }

    static func pcm16(from samples: [Float]) -> Data {
        samples.withUnsafeBufferPointer { pcm16(from: $0) }
    }

    /// The PCM's samples as floats in -1...1.
    static func samples(from pcm: Data) -> [Float] {
        let frames = pcm.count / 2
        return pcm.withUnsafeBytes { raw in
            (0..<frames).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
        }
    }

    /// Little-endian 16-bit PCM as a buffer the engine plays.
    static func buffer(from pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            for i in 0..<frames {
                channel[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
            }
        }
        return buffer
    }

    /// How long `pcm` plays for.
    static func seconds(_ pcm: Data) -> Double {
        Double(pcm.count) / 2 / Double(RemoteProtocol.voiceSampleRate)
    }
}

/// Microphone audio gathered into whole chunks.
struct VoiceChunker: Equatable {
    private var pending = Data()

    /// Adds `pcm` and returns the whole chunks now ready, in order.
    mutating func append(_ pcm: Data) -> [Data] {
        pending.append(pcm)
        var chunks: [Data] = []
        while pending.count >= VoicePCM.chunkBytes {
            chunks.append(pending.prefix(VoicePCM.chunkBytes))
            pending.removeFirst(VoicePCM.chunkBytes)
        }
        return chunks
    }

    /// Bytes waiting for the rest of their chunk.
    var pendingBytes: Int { pending.count }
}

/// The start of each utterance, held back until enough has arrived to play through a
/// late chunk; once playing, what comes goes straight on.
struct VoicePrebuffer: Equatable {
    /// Speech is held back this long before an utterance starts playing.
    static let seconds = 0.3

    private var held = Data()

    /// Takes `pcm` and returns what should play now, if anything. `playing` says whether
    /// an utterance is already going, in which case nothing waits.
    mutating func offer(_ pcm: Data, playing: Bool) -> Data? {
        held.append(pcm)
        guard playing || VoicePCM.seconds(held) >= Self.seconds else { return nil }
        defer { held = Data() }
        return held
    }

    /// What is held back, to play now.
    mutating func flush() -> Data? {
        guard !held.isEmpty else { return nil }
        defer { held = Data() }
        return held
    }

    var heldBytes: Int { held.count }
}
