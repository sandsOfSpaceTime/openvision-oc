// OpenVision OC - PocketVoiceTests.swift
// Pocket mode's parts on their own (docs/fork/PLAN.md section 7): its settings file, the first
// channel of a many-channel microphone, the sounds, and the sentence queue.

import AVFoundation
import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class PocketVoiceTests: XCTestCase {
    // MARK: Settings

    func testSettingsFromAnOlderBuildKeepWhatTheyHave() throws {
        let old = Data(#"{"wakePhrase":"Hey Friday","gracePeriod":1.2,"recognizer":"unknown"}"#.utf8)
        let settings = try JSONDecoder().decode(PocketVoiceSettings.self, from: old)
        XCTAssertEqual(settings.wakePhrase, "Hey Friday")
        XCTAssertEqual(settings.gracePeriod, 1.2)
        XCTAssertEqual(settings.recognizer, .automatic)
        XCTAssertEqual(settings.followUpWindow, 6)
        XCTAssertFalse(settings.usesUpstreamAudioOptions)
        let again = try JSONDecoder().decode(PocketVoiceSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(again, settings)
    }

    func testAnEmptyWakePhraseFallsBack() {
        var settings = PocketVoiceSettings()
        settings.wakePhrase = " , "
        XCTAssertEqual(settings.activeWakePhrase, "Hey Jarvis")
        XCTAssertEqual(AppSettings().pocketVoice.activeWakePhrase, "Hey Jarvis")
    }

    // MARK: Audio

    private func fiveChannels(interleaved: Bool) throws -> AVAudioPCMBuffer {
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 5))
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: interleaved, channelLayout: layout
        )
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
        buffer.frameLength = 64
        let data = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<5 {
            for frame in 0..<64 {
                let value = channel == 0 ? Float(frame) / 64 : -1
                if interleaved {
                    data[0][frame * 5 + channel] = value
                } else {
                    data[channel][frame] = value
                }
            }
        }
        return buffer
    }

    func testOnlyTheFirstOfFiveChannelsIsTaken() throws {
        for interleaved in [false, true] {
            let mono = try XCTUnwrap(MonoBuffer.firstChannel(of: fiveChannels(interleaved: interleaved)))
            XCTAssertEqual(mono.format.channelCount, 1)
            XCTAssertEqual(mono.format.sampleRate, 48_000)
            XCTAssertEqual(mono.frameLength, 64)
            let samples = try XCTUnwrap(mono.floatChannelData?[0])
            XCTAssertEqual((0..<64).map { samples[$0] }, (0..<64).map { Float($0) / 64 }, "interleaved \(interleaved)")
        }
    }

    func testAMonoBufferPassesThrough() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8))
        XCTAssertTrue(MonoBuffer.firstChannel(of: buffer) === buffer)
    }

    func testEverySoundIsShortAndDifferent() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        var seen: Set<[Float]> = []
        for earcon in Earcon.allCases {
            let samples = earcon.samples(rate: 24_000)
            XCTAssertLessThan(samples.count, 24_000 * 6 / 10)
            XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 1, 0.3)
            XCTAssertTrue(seen.insert(samples).inserted)
            XCTAssertEqual(earcon.buffer(format: format)?.frameLength, AVAudioFrameCount(samples.count))
            XCTAssertNoThrow(try AVAudioPlayer(data: earcon.wav()))
        }
    }

    // MARK: The sentence queue

    private final class FakeOutput: SpeechOutput {
        let speechFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)
        private var waiting: [@MainActor (PlayOutcome) -> Void] = []

        func play(_ buffer: AVAudioPCMBuffer, whenDone: @escaping @MainActor (PlayOutcome) -> Void) {
            waiting.append(whenDone)
        }

        func stopSpeech() { playAll() }

        func playNext() {
            if !waiting.isEmpty { waiting.removeFirst()(.played) }
        }

        /// The engine stopped under them.
        func loseAll() {
            let lost = waiting
            waiting = []
            lost.forEach { $0(.lost) }
        }

        func playAll() {
            while !waiting.isEmpty { playNext() }
        }
    }

    private final class FakeRenderer: SpeechRenderer {
        private(set) var texts: [String] = []
        private(set) var voices: [String?] = []
        private var onPart: (@MainActor (RenderedSpeech) -> Void)?

        func render(_ text: String, voice: String?, onPart: @escaping @MainActor (RenderedSpeech) -> Void) {
            texts.append(text)
            voices.append(voice)
            self.onPart = onPart
        }

        func cancel() {}

        /// Nil ends the sentence.
        func deliver(_ buffer: AVAudioPCMBuffer?) { onPart?(buffer.map { RenderedSpeech.sound($0) } ?? .end) }
        func deliver(words: [RenderedWord]) { onPart?(.words(words)) }
    }

    func testSentencesStartWhenThePlayerPlaysThemAndEndWhenHeard() throws {
        let output = FakeOutput()
        let renderer = FakeRenderer()
        let speaker = SentenceSpeaker(output: output, renderer: renderer) { "voice-1" }
        var started: [String] = []
        var idles = 0
        speaker.onStart = { started.append($0) }
        speaker.onIdle = { idles += 1 }
        let sound = try XCTUnwrap(try XCTUnwrap(output.speechFormat).silent(0.2))

        speaker.prepare()
        speaker.speak("One.")
        speaker.speak("Two.")
        XCTAssertEqual(renderer.texts, ["One."])
        renderer.deliver(sound)
        XCTAssertEqual(started, [], "rendered isn't heard")
        output.playNext()
        XCTAssertEqual(started, ["One."])
        renderer.deliver(nil)
        XCTAssertEqual(renderer.texts, ["One.", "Two."], "the next is rendered while one plays")
        XCTAssertEqual(renderer.voices, ["voice-1", "voice-1"])
        output.playAll()
        XCTAssertFalse(speaker.isIdle)
        renderer.deliver(sound)
        renderer.deliver(nil)
        output.playAll()
        XCTAssertEqual(started, ["One.", "Two."])
        XCTAssertTrue(speaker.isIdle)
        XCTAssertEqual(idles, 1)
    }

    /// Which word is playing (docs/fork/DECISIONS.md 119).
    func testThePlayersPositionAndTheSynthesizersMarksGiveEachWordItsTime() throws {
        let output = FakeOutput()
        let renderer = FakeRenderer()
        let speaker = SentenceSpeaker(output: output, renderer: renderer) { nil }
        var progress: [(timeline: SpeechTimeline, position: Duration)] = []
        speaker.onProgress = { progress.append(($0, $1)) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let half = try XCTUnwrap(format.silent(0.5))
        speaker.prepare()
        speaker.speak("One two.")
        // The marks can come before the sound. Float samples: 96,000 bytes a second.
        renderer.deliver(words: [
            RenderedWord(location: 0, length: 3, byteOffset: 0), RenderedWord(location: 4, length: 4, byteOffset: 48_000)
        ])
        renderer.deliver(half)
        renderer.deliver(half)
        renderer.deliver(nil)
        XCTAssertEqual(progress.count, 0, "rendered isn't played")
        output.playAll()
        XCTAssertEqual(progress.count, 3, "after the first slice, the rest of the first buffer, and the second")
        XCTAssertEqual(progress.last?.position, .seconds(1))
        let marks = [
            SpeechTimeline.Mark(location: 0, length: 3, start: .zero),
            SpeechTimeline.Mark(location: 4, length: 4, start: .milliseconds(500))
        ]
        XCTAssertEqual(
            progress.last?.timeline, SpeechTimeline(sentence: "One two.", marks: marks, length: .seconds(1))
        )
        XCTAssertEqual(progress.last?.timeline.isEstimated, false)
    }

    func testWithoutMarksTheWordsAreEstimated() throws {
        let output = FakeOutput()
        let renderer = FakeRenderer()
        let speaker = SentenceSpeaker(output: output, renderer: renderer) { nil }
        var isEstimated: Bool?
        speaker.onProgress = { timeline, _ in isEstimated = timeline.isEstimated }
        speaker.prepare()
        speaker.speak("One two.")
        renderer.deliver(try XCTUnwrap(output.speechFormat).silent(0.2))
        renderer.deliver(nil)
        output.playAll()
        XCTAssertEqual(isEstimated, true)
    }

    func testASentenceLostWithTheEngineIsSaidAgainButNotForEver() throws {
        let output = FakeOutput()
        let renderer = FakeRenderer()
        let speaker = SentenceSpeaker(output: output, renderer: renderer) { nil }
        var started: [String] = []
        var idles = 0
        speaker.onStart = { started.append($0) }
        speaker.onIdle = { idles += 1 }
        let sound = try XCTUnwrap(try XCTUnwrap(output.speechFormat).silent(0.2))
        speaker.speak("One.")
        for loss in 1...SentenceSpeaker.lossLimit {
            renderer.deliver(sound)
            renderer.deliver(nil)
            output.loseAll()
            XCTAssertFalse(speaker.isIdle, "lost isn't heard")
            speaker.restart()
            XCTAssertEqual(renderer.texts.count, loss + 1)
        }
        XCTAssertEqual(started, [])
        output.loseAll()
        speaker.restart()
        XCTAssertTrue(speaker.isIdle)
        XCTAssertEqual(idles, 1)
    }

    func testStopDropsWhatIsStillBeingRendered() throws {
        let output = FakeOutput()
        let renderer = FakeRenderer()
        let speaker = SentenceSpeaker(output: output, renderer: renderer) { nil }
        var started: [String] = []
        speaker.onStart = { started.append($0) }
        speaker.speak("One.")
        speaker.speak("Two.")
        speaker.stop()
        XCTAssertTrue(speaker.isIdle)
        renderer.deliver(try XCTUnwrap(output.speechFormat).silent(0.2))
        output.playAll()
        XCTAssertEqual(started, [])
        XCTAssertEqual(renderer.texts, ["One."])
    }
}

extension AVAudioFormat {
    fileprivate func silent(_ seconds: Double) -> AVAudioPCMBuffer? {
        AVAudioPCMBuffer.silence(seconds, format: self)
    }
}
