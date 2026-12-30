// OpenVision OC - PocketPhotoTests.swift
// Requests that need a photo (docs/fork/DECISIONS.md 127 to 130): said first, taken once, sent with the
// request or explained, and dropped when you stop. Also the photo's size, and the toolkit's reasons. The
// capture itself runs against Meta's mock glasses in OpenVisionUITests.

import ImageIO
import MWDATCamera
import MWDATCore
import OVCore
import UIKit
import XCTest
@testable import OpenVision

@MainActor
final class PocketPhotoTests: XCTestCase {
    private var rig: PocketRig!
    private var pocketMode: PocketModeController { rig.pocketMode }

    override func setUp() async throws {
        rig = PocketRig()
        rig.camera.data = Self.jpeg(width: 2_400, height: 1_800)
    }

    override func tearDown() async throws {
        rig.tearDown()
        rig = nil
    }

    nonisolated private static func jpeg(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            for index in 0..<40 {
                UIColor(hue: CGFloat(index) / 40, saturation: 1, brightness: 1, alpha: 1).setFill()
                context.fill(CGRect(x: index * width / 40, y: 0, width: width / 40, height: height))
            }
        }
    }

    /// Asks for a photo, and hears "Taking a photo" to its end.
    private func askForPhoto(_ request: String = "Hey Jarvis, what am I looking at?") async {
        await rig.say(request)
        rig.speaker.finishAll()
        await rig.pass(.milliseconds(100))
    }

    // MARK: Asking

    func testThePhotoIsAnnouncedTakenAndSentWithTheQuestion() async throws {
        let socket = try await rig.armed()
        await rig.say("Hey Jarvis, what am I looking at?")
        XCTAssertEqual(pocketMode.state, .thinking(unsent: nil))
        XCTAssertEqual(rig.speaker.spoken, ["Taking a photo."])
        await rig.pass(.milliseconds(300))
        XCTAssertEqual(rig.camera.asked, 0, "not before you have heard it")
        rig.speaker.finishAll()
        await rig.pass(.milliseconds(100))

        let request = try await socket.nextRequest()
        XCTAssertEqual(request.method, "chat.send")
        XCTAssertEqual(request.params["message"]?.string, "[voice] what am I looking at?")
        guard case .array(let attachments)? = request.params["attachments"], let sent = attachments.first else {
            return XCTFail("the photo should be attached")
        }
        XCTAssertEqual(sent["mimeType"]?.string, "image/jpeg")
        XCTAssertEqual(sent["width"]?.number, 1_600)
        XCTAssertEqual(sent["height"]?.number, 1_200)
        XCTAssertEqual(rig.camera.asked, 1)
        XCTAssertEqual(rig.questions, ["what am I looking at?"], "once in History")
        XCTAssertEqual(rig.camera.saved, [], "in memory only")
        XCTAssertEqual(pocketMode.photos.count, 1)
        XCTAssertTrue(pocketMode.diagnosticLines.contains { $0.hasPrefix("Photo: standalone, new session") })
    }

    func testAnOrdinaryQuestionTakesNoPhoto() async throws {
        let socket = try await rig.armed()
        await rig.say("Hey Jarvis, read this message aloud")
        let request = try await socket.nextRequest()
        XCTAssertNil(request.params["attachments"])
        XCTAssertEqual(rig.camera.asked, 0)
    }

    func testAVoiceThatNeverEndsDoesNotHoldThePhoto() async throws {
        _ = try await rig.armed()
        await rig.say("Hey Jarvis, take a photo")
        await rig.pass(.seconds(4))
        XCTAssertEqual(rig.camera.asked, 1)
    }

    func testPhotosAreSavedOnlyWhenAsked() async throws {
        rig.settings.savesPhotos = true
        let socket = try await rig.armed()
        await askForPhoto()
        _ = try await socket.nextRequest()
        await rig.eventually("saved") { rig.camera.saved.count == 1 }
        XCTAssertEqual(rig.camera.saved, [rig.camera.data], "the original")
    }

    // MARK: No photo

    func testARefusalIsSpokenInFullAndNothingIsSent() async throws {
        rig.camera.problem = .tooHot
        let socket = try await rig.armed()
        await askForPhoto()
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertEqual(rig.speaker.spoken.last, GlassesProblem.tooHot.message)
        XCTAssertEqual(rig.audio.played.last, .error)

        // Voice goes on, and the next request is the first the gateway gets: no run to interrupt.
        rig.speaker.finishAll()
        await rig.pass(.seconds(3))
        await rig.say("Hey Jarvis, what time is it?")
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.params["message"]?.string, "[voice] what time is it?")
        XCTAssertNil(request.params["queueMode"])
    }

    func testStoppingPocketModeCancelsThePhoto() async throws {
        rig.camera.isSlow = true
        _ = try await rig.armed()
        await askForPhoto()
        XCTAssertEqual(rig.camera.asked, 1)
        pocketMode.stop(.button)
        await rig.eventually("cancelled") { rig.camera.cancelled == 1 }
        await rig.eventually("the camera's session ends") { rig.camera.releases > 0 }
        XCTAssertEqual(pocketMode.photos.count, 0)
    }

    func testTheWakePhraseCancelsThePhotoAndTakesTheNextRequest() async throws {
        rig.camera.isSlow = true
        let socket = try await rig.armed()
        await askForPhoto()
        await rig.pass(.seconds(3))
        await rig.say("Hey Jarvis, what time is it?")
        await rig.eventually("cancelled") { rig.camera.cancelled == 1 }
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.params["message"]?.string, "[voice] what time is it?")
        XCTAssertNil(request.params["attachments"])
    }

    /// Build 10.5: "stop" right after "Taking a photo" did nothing (D45).
    func testStopOnItsOwnCancelsThePhotoBeforeItIsTaken() async throws {
        let socket = try await rig.armed()
        await rig.say("Hey Jarvis, what am I looking at?")
        XCTAssertEqual(rig.speaker.spoken, ["Taking a photo."])
        // The microphone hears the app's own words first.
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        rig.hear("Taking a photo")
        await rig.pass(.milliseconds(400))
        rig.hear("Taking a photo. Stop")
        await rig.pass(.milliseconds(300))
        rig.audio.events.speechEnded()
        rig.hear("Taking a photo. Stop.", final: true)
        await rig.pass(.milliseconds(500))
        XCTAssertEqual(pocketMode.state, .armed)
        await rig.pass(.seconds(5))
        XCTAssertEqual(rig.camera.asked, 0)
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.method, "chat.abort", "nothing is sent")
    }

    func testStopOnItsOwnCancelsThePhotoWhileItIsTaken() async throws {
        rig.camera.isSlow = true
        let socket = try await rig.armed()
        await askForPhoto()
        XCTAssertEqual(rig.camera.asked, 1)
        await rig.say("Stop")
        XCTAssertEqual(pocketMode.state, .armed)
        await rig.eventually("cancelled") { rig.camera.cancelled == 1 }
        XCTAssertEqual(rig.audio.played.last, .armed, "you hear that it worked")
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.method, "chat.abort", "nothing is sent")
        XCTAssertEqual(pocketMode.photos.count, 0)
    }

    // MARK: Refused (decision 133)

    /// What `PhotoRetry` does with tries that end like this, and how many it makes.
    private func take(_ tries: [Result<String, any Error>]) async -> (result: Result<String, any Error>, count: Int) {
        var left = tries
        do {
            let photo = try await PhotoRetry.take { try left.removeFirst().get() }
            return (.success(photo), tries.count - left.count)
        } catch {
            return (.failure(error), tries.count - left.count)
        }
    }

    /// Build 10.5: four photos refused at "heat none, battery 80%", all in a resumed session.
    func testAnUnexplainedRefusalInAResumedSessionIsTriedOnceInANewOne() async {
        let cool = GlassesProblem(.deviceHealthCritical, thermal: ThermalLevel.none, battery: 80)
        let refused = PhotoRefused(problem: cool, wasResumed: true)
        let again = PhotoRefused(problem: cool, wasResumed: false)

        let worked = await take([.failure(refused), .success("photo")])
        XCTAssertEqual(try? worked.result.get(), "photo")
        XCTAssertEqual(worked.count, 2)

        let failed = await take([.failure(refused), .failure(again), .success("a third")])
        XCTAssertEqual(failed.count, 2, "once")
        XCTAssertThrowsError(try failed.result.get()) { XCTAssertEqual(($0 as? PhotoRefused)?.problem, cool) }

        let new = await take([.failure(again), .success("photo")])
        XCTAssertEqual(new.count, 1, "a new session is refused for good")
    }

    func testARefusalTheReadingsExplainIsNotTriedAgain() async {
        for problem in [GlassesProblem.tooHot, .batteryLow, .peakPower, .hingesClosed, .cameraPermissionDenied] {
            let taken = await take([.failure(PhotoRefused(problem: problem, wasResumed: true)), .success("photo")])
            XCTAssertEqual(taken.count, 1, problem.kind)
        }
    }

    // MARK: Size

    func testAPhotoIsMadeSmallerUntilItFits() async throws {
        let original = Self.jpeg(width: 1_800, height: 2_400)
        let photo = try await FittedPhoto.fit(original, within: .unknown)
        XCTAssertEqual([photo.width, photo.height], [1_200, 1_600])
        XCTAssertEqual(UIImage(data: photo.data)?.size, CGSize(width: 1_200, height: 1_600))
        let small = try await FittedPhoto.fit(Self.jpeg(width: 640, height: 480), within: .unknown)
        XCTAssertEqual([small.width, small.height], [640, 480], "never enlarged")
    }

    func testAPhotoThatCannotFitOrBeReadSaysSo() async throws {
        let policy = try JSONDecoder().decode(
            HelloOk.Policy.self, from: Data(#"{"maxPayload":33000,"maxBufferedBytes":1,"tickIntervalMs":1}"#.utf8)
        )
        await assertThrows(.photoTooBig) {
            _ = try await FittedPhoto.fit(Self.jpeg(width: 1_600, height: 1_200), within: PhotoLimits(policy))
        }
        await assertThrows(.photoFailed) {
            _ = try await FittedPhoto.fit(Data("not a photo".utf8), within: .unknown)
        }
    }

    private func assertThrows(_ problem: GlassesProblem, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("it should fail")
        } catch {
            XCTAssertEqual(error as? GlassesProblem, problem)
        }
    }

    // MARK: The toolkit's reasons

    /// The mock glasses have no control for peak power, and take photos at 2% battery, so both are checked here.
    func testCriticalHealthIsToldApartByTheGlassesReadings() {
        let critical = PhotoError.deviceHealthCritical
        XCTAssertEqual(GlassesProblem(critical, thermal: .severe, battery: 5), .tooHot)
        XCTAssertEqual(GlassesProblem(critical, thermal: ThermalLevel.none, battery: 5), .batteryLow)
        let cool = GlassesProblem(critical, thermal: ThermalLevel.none, battery: 80)
        XCTAssertEqual(cool.message, "The glasses refused the photo, though they aren't hot and their battery is at "
            + "80 percent. Try again in a minute, or turn them off and on.")
        XCTAssertEqual(cool.kind, "healthCritical")
        XCTAssertTrue(cool.refusesPhotos)
        // Without both readings nobody can say what it isn't.
        XCTAssertEqual(GlassesProblem(critical, thermal: ThermalLevel.none, battery: nil), .healthCritical)
        XCTAssertEqual(GlassesProblem(critical, thermal: .moderate, battery: 80), .healthCritical)
        XCTAssertEqual(GlassesProblem(critical, thermal: nil, battery: nil), .healthCritical)
        XCTAssertEqual(GlassesProblem(StreamError.peakPowerLimit), .peakPower)
        XCTAssertEqual(GlassesProblem(DeviceSessionError.batteryCritical), .batteryLow)
        XCTAssertEqual(GlassesProblem(DeviceSessionError.peakPowerShutdown), .peakPower)
    }

    func testOnlyARealRefusalSkipsTheStream() {
        let refusals: [GlassesProblem] = [
            .tooHot, .batteryLow, .peakPower, .healthCritical, .hingesClosed, .cameraPermissionDenied, .notConnected
        ]
        XCTAssertTrue(refusals.allSatisfy(\.refusesPhotos))
        for error in [PhotoError.notReady, .busy, .serviceUnavailable, .captureFailure(underlying: nil)] {
            XCTAssertFalse(GlassesProblem(error, thermal: nil, battery: nil).refusesPhotos)
        }
        let hot = PhotoError.sessionSetupFailed(underlying: StreamError.thermalHot)
        XCTAssertEqual(GlassesProblem(hot, thermal: nil, battery: nil), .tooHot)
    }

    // MARK: Settings

    func testSettingsFromAnOlderBuildGetThePhotoDefaults() throws {
        let old = try JSONDecoder().decode(PocketVoiceSettings.self, from: Data(#"{"wakePhrase":"Hey Friday"}"#.utf8))
        XCTAssertEqual(old.photoPhrases, "read this")
        XCTAssertFalse(old.savesPhotos)
        XCTAssertFalse(old.startsWhenOpened)
        XCTAssertTrue(old.speaksBriefings)
        XCTAssertEqual(old.wakePhrase, "Hey Friday")
    }
}
