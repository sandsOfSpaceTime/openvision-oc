// OpenVision OC - BriefingQueueTests.swift
// When a message you didn't ask for is spoken, and when it only stays in Chat (docs/fork/DECISIONS.md 136).

@testable import OVCore
import Testing

struct BriefingQueueTests {
    private static let ready = BriefingQueue.Moment(
        isConnected: true, isArmed: true, isQuiet: true, isPrivate: true, isWorn: true
    )

    private func queue(_ texts: String..., at time: Duration = .zero) -> BriefingQueue {
        var queue = BriefingQueue()
        for text in texts {
            queue.add(.init(text: text, arrived: time))
        }
        return queue
    }

    @Test("Spoken only when armed, quiet, connected, in a headset, and with the glasses saying they're worn")
    func moments() {
        #expect(Self.ready.wait == nil)
        func wait(_ change: (inout BriefingQueue.Moment) -> Void) -> BriefingQueue.Wait? {
            var moment = Self.ready
            change(&moment)
            return moment.wait
        }
        #expect(wait { $0.isConnected = false } == .connection)
        #expect(wait { $0.isArmed = false } == .turn)
        #expect(wait { $0.isQuiet = false } == .quiet)
        #expect(wait { $0.isPrivate = false } == .output)
        #expect(wait { $0.isWorn = false } == .worn)
        #expect(wait { $0.isWorn = nil } == .worn, "glasses that don't say it aren't worn")
    }

    @Test("Oldest first, and only the newest three")
    func order() {
        var queue = queue("one", "two", "three")
        #expect(queue.add(.init(text: "four", arrived: .zero)) == 1)
        #expect(queue.count == 3)
        #expect(queue.next()?.text == "two")
        #expect(queue.next()?.text == "three")
        #expect(queue.next()?.text == "four")
        #expect(queue.next() == nil)
        #expect(queue.isEmpty)
    }

    @Test("After ten minutes a message is old news")
    func patience() {
        var queue = queue("old")
        queue.add(.init(text: "new", arrived: .seconds(60)))
        #expect(queue.dropLate(at: .seconds(599)) == 0)
        #expect(queue.dropLate(at: .seconds(600)) == 1)
        #expect(queue.next()?.text == "new")
    }

    @Test("One that was cut comes first again, no younger, and not in place of newer ones")
    func putBack() {
        var queue = queue("one", "two")
        let cut = queue.next()
        #expect(cut?.text == "one")
        if let cut { queue.putBack(cut) }
        #expect(queue.next() == cut)

        queue.add(.init(text: "three", arrived: .zero))
        queue.add(.init(text: "four", arrived: .zero))
        if let cut { queue.putBack(cut) }
        #expect(queue.count == 3)
        #expect(queue.next()?.text == "two")
    }
}
