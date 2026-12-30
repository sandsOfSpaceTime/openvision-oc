// OpenVision OC - PhotoTests.swift
// Which requests take a photo, how one is taken, how big it may be and what Diagnostics says
// (docs/fork/DECISIONS.md 127 and 128).

import Foundation
import OVCore
import Testing

struct PhotoIntentTests {
    @Test("These take a photo", arguments: [
        "What am I looking at?", "Take a photo and tell me the price.", "What’s in front of me?", "Look at this",
        "Whats in front of me", "Tell me, what is this?", "Can you see?", "Read this.", "please READ THIS"
    ])
    func matches(_ request: String) {
        #expect(PhotoIntent().matches(request))
    }

    @Test("These don't", arguments: [
        "Read this message aloud", "What is this week's weather?", "Can you see if I have mail?",
        "Take a photographer's advice", "What do you seek", "I like looking at things", ""
    ])
    func ignores(_ request: String) {
        #expect(!PhotoIntent().matches(request))
    }

    @Test("Your list adds phrases, and an empty one leaves upstream's")
    func list() {
        let own = PhotoIntent(list: "check the label, , Scan it")
        #expect(own.matches("Check the label for sugar"))
        #expect(own.matches("scan it"))
        #expect(!own.matches("read this"))
        #expect(!PhotoIntent(list: "").matches("read this"))
        #expect(PhotoIntent(list: "").matches("take a picture"))
    }
}

struct PhotoAttemptTests {
    /// Runs events through a started attempt. Returns the actions of the last one, without timers.
    private func run(_ events: [PhotoAttempt.Event]) -> [PhotoAttempt.Action] {
        var attempt = PhotoAttempt()
        var last = attempt.start()
        for event in events { last = attempt.handle(event) }
        return last.filter { if case .startTimer = $0 { false } else { true } }
    }

    @Test("A standalone photo needs no stream")
    func standalone() {
        #expect(run([]) == [.startPhoto])
        #expect(run([.photoStarted]) == [.takePhoto])
        #expect(run([.photoStarted, .photoArrived]) == [.finish(.standalone)])
    }

    @Test("A camera that doesn't start is woken with a stream, which stops before the photo")
    func waking() {
        var events: [PhotoAttempt.Event] = [.timeout(.startingPhoto)]
        #expect(run(events) == [.startStream])
        events.append(.streamStarted)
        #expect(run(events) == [.startPhoto])
        events.append(.photoStarted)
        #expect(run(events) == [.stopStream])
        #expect(run(events + [.timeout(.stoppingStream)]) == [.takePhoto])
        events.append(.streamStopped)
        #expect(run(events) == [.takePhoto])
        #expect(run(events + [.photoArrived]) == [.finish(.standaloneAfterWaking)])
    }

    @Test("A failed or slow photo goes to a stream", arguments: [
        PhotoAttempt.Event.photoFailed, .timeout(.takingPhoto)
    ])
    func fallback(_ failure: PhotoAttempt.Event) {
        var events: [PhotoAttempt.Event] = [.photoStarted, failure]
        #expect(run(events) == [.stopPhoto])
        events.append(.photoStopped)
        #expect(run(events) == [.startStream])
        events.append(.streamStarted)
        #expect(run(events) == [.takeFromStream])
        #expect(run(events + [.streamPhotoArrived]) == [.finish(.stream)])
        #expect(run(events + [.streamFailed]) == [.useLiveFrame])
        #expect(run(events + [.timeout(.takingFromStream)]) == [.useLiveFrame])
    }

    @Test("A stream that already runs is used as it is")
    func streamThatRuns() {
        #expect(run([
            .timeout(.startingPhoto), .streamStarted, .timeout(.wakingCamera), .photoStopped
        ]) == [.takeFromStream])
    }

    @Test("What comes late changes nothing")
    func late() {
        #expect(run([.photoStarted, .timeout(.startingPhoto)]).isEmpty)
        #expect(run([.photoStarted, .photoArrived, .photoFailed]).isEmpty)
        #expect(run([.photoStarted, .photoFailed, .photoArrived]).isEmpty)
    }

    @Test("Every wait has a limit")
    func limits() {
        var attempt = PhotoAttempt()
        #expect(attempt.start().contains(.startTimer(.startingPhoto, .seconds(3))))
        #expect(attempt.handle(.photoStarted).contains(.startTimer(.takingPhoto, .seconds(15))))
        #expect(attempt.handle(.photoFailed).contains(.startTimer(.stoppingPhoto, .seconds(2))))
        #expect(attempt.handle(.photoStopped).contains(.startTimer(.startingStream, .seconds(8))))
        #expect(attempt.handle(.streamStarted).contains(.startTimer(.takingFromStream, .seconds(11))))
    }
}

struct PhotoRefusalTests {
    private func reason(_ isHot: Bool?, _ battery: Int?) -> PhotoRefusal.Reason {
        PhotoRefusal(isHot: isHot, battery: battery, wasResumed: true).reason
    }

    @Test("The glasses' readings say why, or that it's neither heat nor the battery")
    func reasons() {
        #expect(reason(true, 5) == .heat)
        #expect(reason(true, nil) == .heat)
        #expect(reason(false, 10) == .battery)
        #expect(reason(nil, 3) == .battery)
        #expect(reason(false, 80) == .neither)
        #expect(reason(nil, 80) == .unknown)
        #expect(reason(false, nil) == .unknown)
    }

    @Test("Build 10.5: refused in a resumed session at 80%, it is tried again; in a new session it isn't")
    func triesAgain() {
        #expect(PhotoRefusal(isHot: false, battery: 80, wasResumed: true).triesAgain)
        #expect(!PhotoRefusal(isHot: false, battery: 80, wasResumed: false).triesAgain)
        #expect(PhotoRefusal(isHot: nil, battery: nil, wasResumed: true).triesAgain)
        #expect(!PhotoRefusal(isHot: true, battery: 80, wasResumed: true).triesAgain)
        #expect(!PhotoRefusal(isHot: false, battery: 9, wasResumed: true).triesAgain)
    }
}

struct PhotoLimitsTests {
    private func policy(payload: Int, image: Int?) throws -> HelloOk.Policy {
        var json: [String: Any] = ["maxPayload": payload, "maxBufferedBytes": 1, "tickIntervalMs": 1]
        if let image { json["attachments"] = ["maxBytes": image, "maxImageBytes": image] }
        return try JSONDecoder().decode(HelloOk.Policy.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("The smaller of the image limit and what fits a frame")
    func smaller() throws {
        #expect(try PhotoLimits(policy(payload: 26_214_400, image: 6_291_456)).maxBytes == 6_291_456)
        let tight = try PhotoLimits(policy(payload: 1_000_000, image: 6_291_456)).maxBytes
        #expect(tight < 750_000 && tight > 600_000)
        #expect(try PhotoLimits(policy(payload: 1_000_000, image: nil)).maxBytes == tight)
        #expect(try PhotoLimits(policy(payload: 10, image: 10)).maxBytes == 0)
    }

    @Test("A photo at the limit fits the frame, whatever its bytes")
    func fits() throws {
        let limit = try PhotoLimits(policy(payload: 200_000, image: nil)).maxBytes
        // Base64 of 0xFF is all slashes: the worst case would be twice as long.
        var bytes = Data(count: limit)
        var seed: UInt64 = 7
        for index in bytes.indices {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[index] = UInt8(truncatingIfNeeded: seed >> 33)
        }
        let turn = ChatTurn(
            sessionKey: "agent:main:test", message: String(repeating: "word ", count: 400),
            attachments: [.jpeg(bytes, width: 1_600, height: 1_200)]
        )
        #expect(try JSONEncoder().encode(turn.params).count < 200_000)
    }
}

struct PhotoRecordTests {
    @Test("The line in Diagnostics")
    func summary() {
        let record = PhotoRecord(
            path: .stream, isNewSession: false, requestToJPEG: .milliseconds(4_250), captureToJPEG: .seconds(2),
            receivedBytes: 900_000, width: 1_600, height: 1_200, sentBytes: 410_000
        )
        #expect(record.summary == "stream, resumed session, request to JPEG 4250 ms, capture to JPEG 2000 ms, "
            + "received 900000 bytes, sent 1600 x 1200, 410000 bytes")
    }
}
