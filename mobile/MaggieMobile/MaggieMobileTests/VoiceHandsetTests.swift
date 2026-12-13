import AVFoundation
import Foundation
import MaggieRemote
import Testing
@testable import Maggie

@MainActor
struct VoiceHandsetTests {
    @Test func theMicrophoneGoesOutInTenthsOfASecond() {
        var chunker = VoiceChunker()
        #expect(chunker.append(Data(count: 7000)).map(\.count) == [VoicePCM.chunkBytes])
        #expect(chunker.pendingBytes == 7000 - VoicePCM.chunkBytes)
        #expect(chunker.append(Data(count: 2600)).map(\.count) == [VoicePCM.chunkBytes])
        #expect(chunker.append(Data(count: 10_000)).map(\.count) == [VoicePCM.chunkBytes, VoicePCM.chunkBytes])
        #expect(VoicePCM.chunkBytes == 4800)
    }

    @Test func anUtteranceStartsOnceEnoughHasArrivedThenFlowsStraightThrough() {
        var prebuffer = VoicePrebuffer()
        let tenth = Data(count: VoicePCM.chunkBytes)
        #expect(prebuffer.offer(tenth, playing: false) == nil)
        #expect(prebuffer.offer(tenth, playing: false) == nil)
        #expect(prebuffer.offer(tenth, playing: false)?.count == 3 * VoicePCM.chunkBytes)
        #expect(prebuffer.heldBytes == 0)
        #expect(prebuffer.offer(tenth, playing: true)?.count == VoicePCM.chunkBytes)
    }

    @Test func aShortUtteranceIsFlushedRatherThanLost() {
        var prebuffer = VoicePrebuffer()
        #expect(prebuffer.offer(Data(count: 1000), playing: false) == nil)
        #expect(prebuffer.flush()?.count == 1000)
        #expect(prebuffer.flush() == nil)
    }

    @Test func speechPlaysOutLoudUnlessHeldToTheEarOrOnHeadphones() {
        #expect(VoiceHandsetAudio.outputOverride(for: [.builtInReceiver], nearFace: false) == .speaker)
        #expect(VoiceHandsetAudio.outputOverride(for: [.builtInSpeaker], nearFace: false) == .speaker)
        #expect(VoiceHandsetAudio.outputOverride(for: [.builtInSpeaker], nearFace: true) == AVAudioSession.PortOverride.none)
        #expect(VoiceHandsetAudio.outputOverride(for: [.headphones], nearFace: false) == nil)
        #expect(VoiceHandsetAudio.outputOverride(for: [.bluetoothHFP], nearFace: true) == nil)
        #expect(VoiceHandsetAudio.outputOverride(for: [], nearFace: false) == nil)
    }

    @Test func theRestOfTheDeviceIsTurnedDownAsLittleAsAppleAllows() {
        let ducking = VoiceHandsetAudio.duckingConfiguration
        #expect(ducking.duckingLevel == .min)
        #expect(!ducking.enableAdvancedDucking.boolValue)
    }

    @Test func pcmRoundTrips() {
        let pcm = VoicePCM.pcm16(from: [0, 0.5, -1, 1])
        #expect(pcm.count == 8)
        let samples = VoicePCM.samples(from: pcm)
        #expect(abs(samples[0]) < 0.0001)
        #expect(abs(samples[1] - 0.5) < 0.001)
        #expect(samples[2] == -1)
        #expect(abs(samples[3] - 1) < 0.001)
        #expect(abs(VoicePCM.seconds(Data(count: 48_000)) - 1) < 0.0001)
    }

    @Test func theStatusSaysWhatTheVoiceIsDoing() {
        #expect(VoiceHandset.statusText(for: nil, connected: false, available: false) == "Not connected to the Mac")
        #expect(VoiceHandset.statusText(for: nil, connected: true, available: false).contains("update"))
        #expect(VoiceHandset.statusText(for: nil, connected: true, available: true) == "Asking the Mac…")
        #expect(VoiceHandset.statusText(for: VoiceState(phase: .off), connected: true, available: true) == "Voice is off")
        #expect(VoiceHandset.statusText(for: VoiceState(phase: .live), connected: true, available: true) == "Listening")
        #expect(VoiceHandset.statusText(for: VoiceState(phase: .live, muted: true), connected: true, available: true) == "Muted")
        #expect(VoiceHandset.statusText(for: VoiceState(phase: .live, userSpeaking: true), connected: true, available: true) == "Hearing you…")
        #expect(VoiceHandset.statusText(for: VoiceState(phase: .live, workingOn: "tell_session"), connected: true, available: true) == "Working: tell session")
        #expect(VoiceHandset.statusText(for: VoiceState(phase: .failed, error: "No key"), connected: true, available: true) == "No key")
        #expect(VoiceHandset.isOn(VoiceState(phase: .paused)))
        #expect(!VoiceHandset.isOn(VoiceState(phase: .failed)))
    }

    @Test func turnsAreKeptInOrderAndReplacedByID() {
        let voice = VoiceHandset()
        voice.received(.voiceTurn(VoiceTurnMessage(id: "a", role: .user, text: "hello", at: Date())))
        voice.received(.voiceTurn(VoiceTurnMessage(id: "b", role: .assistant, text: "hi", at: Date())))
        voice.received(.voiceTurn(VoiceTurnMessage(id: "a", role: .user, text: "hello there", at: Date())))
        #expect(voice.turns.map(\.text) == ["hello there", "hi"])
        voice.received(.voiceState(VoiceState(phase: .live, handsetName: "Mac")))
        #expect(voice.isOn)
        #expect(!voice.isHandset)
        #expect(!voice.capturing)
    }
}
