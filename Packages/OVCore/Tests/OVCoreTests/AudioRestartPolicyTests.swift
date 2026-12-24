// OpenVision OC - AudioRestartPolicyTests.swift
// When the audio engine is started again (docs/fork/PLAN.md section 7): build 6.4's loop on the phone's
// own microphone, the glasses' flicker, real device changes, the limit, and voice processing's retries.

import OVCore
import Testing

struct AudioRestartPolicyTests {
    private typealias Policy = AudioRestartPolicy

    private let phone = Policy.Devices(input: "phone mic", output: "speaker")
    private let glasses = Policy.Devices(input: "glasses", output: "glasses")

    private func running(_ devices: Policy.Devices) -> Policy.Reading {
        .init(devices: devices, isRunning: true, canStartAgain: true)
    }

    private func stopped(_ devices: Policy.Devices, canStartAgain: Bool = true) -> Policy.Reading {
        .init(devices: devices, isRunning: false, canStartAgain: canStartAgain)
    }

    @Test func notificationsAloneNeverRestartARunningEngine() {
        // Build 6.4 on the phone's own microphone: "configuration change" after every start.
        var policy = Policy()
        for second in 0..<30 {
            #expect(policy.decide(running(phone), at: .seconds(second)) == .keep)
        }
        // A format that reads differently doesn't matter while the engine runs.
        let other = Policy.Reading(devices: phone, isRunning: true, canStartAgain: false)
        #expect(policy.decide(other, at: .seconds(31)) == .keep)
    }

    @Test func theRouteAfterTheFirstStartIsNotAChange() {
        var policy = Policy()
        #expect(policy.decide(running(glasses), at: .zero) == .keep)
        #expect(policy.decide(running(glasses), at: .seconds(1)) == .keep)
    }

    @Test func aStoppedEngineIsStartedAgainThenRebuilt() {
        var policy = Policy()
        #expect(policy.decide(running(phone), at: .zero) == .keep)
        #expect(policy.decide(stopped(phone), at: .seconds(1)) == .startAgain)
        #expect(policy.decide(stopped(phone), at: .seconds(2)) == .rebuild(voiceProcessing: true))
        #expect(policy.decide(running(phone), at: .seconds(3)) == .keep)
        // Later it's a new problem.
        #expect(policy.decide(stopped(phone), at: .seconds(60)) == .startAgain)
    }

    @Test func anEngineThatCannotStartAgainIsRebuilt() {
        var policy = Policy()
        let gone = stopped(phone, canStartAgain: false)
        #expect(policy.decide(gone, at: .zero) == .rebuild(voiceProcessing: true))
    }

    @Test func aRealDeviceChangeRebuilds() {
        var policy = Policy()
        _ = policy.decide(running(phone), at: .zero)
        #expect(policy.decide(running(glasses), at: .seconds(1)) == .rebuild(voiceProcessing: true))
        #expect(policy.decide(running(glasses), at: .seconds(2)) == .keep)
        #expect(policy.decide(running(phone), at: .seconds(3)) == .rebuild(voiceProcessing: true))
    }

    @Test func afterThreeQuickRestartsItRunsWithoutVoiceProcessingThenGivesUp() {
        var policy = Policy()
        var decisions: [Policy.Decision] = []
        for step in 0..<7 {
            decisions.append(policy.decide(stopped(phone, canStartAgain: false), at: .milliseconds(500 * step)))
        }
        #expect(decisions == [
            .rebuild(voiceProcessing: true), .rebuild(voiceProcessing: true), .rebuild(voiceProcessing: true),
            .rebuild(voiceProcessing: false), .rebuild(voiceProcessing: false), .rebuild(voiceProcessing: false),
            .giveUp
        ])
    }

    @Test func anotherDeviceStartsTheCountAgain() {
        var policy = Policy()
        for step in 0..<4 {
            _ = policy.decide(stopped(phone, canStartAgain: false), at: .milliseconds(500 * step))
        }
        #expect(policy.decide(stopped(glasses, canStartAgain: false), at: .seconds(3)) == .rebuild(voiceProcessing: true))
    }

    @Test func aFlappingRouteIsLeftAloneWhileTheEngineRuns() {
        var policy = Policy()
        var decisions: [Policy.Decision] = []
        for step in 0..<20 {
            decisions.append(policy.decide(running(step.isMultiple(of: 2) ? phone : glasses), at: .milliseconds(400 * step)))
        }
        #expect(!decisions.contains(.giveUp))
        #expect(decisions.filter { $0 != .keep }.count <= 2 * 2 * Policy.limit)
        #expect(decisions.last == .keep)
    }

    @Test func voiceProcessingIsTriedAgainAFewTimes() {
        var policy = Policy()
        #expect(policy.nextVoiceProcessingRetry() == nil, "nothing has started")
        _ = policy.decide(running(phone), at: .zero)
        #expect(policy.nextVoiceProcessingRetry() == .seconds(5))
        #expect(policy.nextVoiceProcessingRetry() == .seconds(20))
        #expect(policy.nextVoiceProcessingRetry() == .seconds(60))
        #expect(policy.nextVoiceProcessingRetry() == nil)
        // The glasses come back: another route, another chance.
        _ = policy.decide(running(glasses), at: .seconds(100))
        #expect(policy.nextVoiceProcessingRetry() == .seconds(5))
    }

    @Test func aRouteThatNeededNoVoiceProcessingStaysSoUntilItHolds() {
        var policy = Policy()
        for step in 0..<4 {
            _ = policy.decide(stopped(phone, canStartAgain: false), at: .milliseconds(500 * step))
        }
        #expect(policy.decide(stopped(phone), at: .seconds(60)) == .rebuild(voiceProcessing: false))
        policy.voiceProcessingHolds()
        #expect(policy.decide(stopped(phone), at: .seconds(120)) == .startAgain)
    }
}
