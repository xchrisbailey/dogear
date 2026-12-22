import DogearCore
import Foundation
import Testing

/// Periodic audiobook playback keeps the local Position and Outbox current on every tick while
/// throttling Shared position pushes to the Server; immediate transitions flush at once.
struct AudiobookFlushThrottleTests {
    @Test func standardIntervalIsThirtySeconds() {
        let throttle = AudiobookFlushThrottle()
        #expect(throttle.interval == .seconds(30))
    }

    @Test func periodicTicksFlushOnlyOncePerInterval() {
        var throttle = AudiobookFlushThrottle()
        let start = ContinuousClock.now

        let results = [0, 5, 15, 29, 30, 35, 60].map {
            throttle.shouldFlushPeriodic(at: start + .seconds($0))
        }
        #expect(results == [true, false, false, false, true, false, true])
    }

    @Test func immediateFlushStartsAFullIntervalWindow() {
        var throttle = AudiobookFlushThrottle()
        let start = ContinuousClock.now

        throttle.flushed(at: start)
        let afterStart = [5, 29, 30].map {
            throttle.shouldFlushPeriodic(at: start + .seconds($0))
        }
        #expect(afterStart == [false, false, true])

        // Mid-window immediate flush pushes the next periodic flush out by a full interval.
        throttle.flushed(at: start + .seconds(40))
        let afterMidWindow = [60, 69, 70].map {
            throttle.shouldFlushPeriodic(at: start + .seconds($0))
        }
        #expect(afterMidWindow == [false, false, true])
    }

    @Test func resumingAfterALongPauseFlushesOnFirstPeriodicTick() {
        var throttle = AudiobookFlushThrottle()
        let start = ContinuousClock.now

        throttle.flushed(at: start)
        let shouldFlush = throttle.shouldFlushPeriodic(at: start + .seconds(2 * 3600))
        #expect(shouldFlush)
    }

    @Test func localPositionAndOutboxStayCurrentWhileServerPushesAreThrottled() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "dogear-throttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try PositionStore(url: directory.appending(path: "Positions.store"))
        let positions = Positions(store: store, clock: TestClock(Date(timeIntervalSince1970: 1_800_000_000)))

        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.projectHailMary])
        let account = Account(urlSession: server.session, tokenStore: InMemoryTokenStore())
        _ = try await account.signIn(address: FakeGrimmory.address, username: "reader", password: "correct horse")
        let shared = SharedPositions(account: account)

        func pushes() -> [FakeGrimmory.Request] {
            server.requests.filter { $0.method == "PUT" && $0.path == "/api/v1/app/books/5/progress" }
        }

        func location(seconds: Int) -> Position.Location {
            .audiobook(AudiobookLocation(
                trackIndex: 0,
                milliseconds: seconds * 1000,
                throughBook: Double(seconds * 1000) / 58_253_000
            ))
        }

        var throttle = AudiobookFlushThrottle()
        let start = ContinuousClock.now

        for seconds in stride(from: 5, through: 35, by: 5) {
            let loc = location(seconds: seconds)
            try await positions.record(loc, bookFileID: 5, bookID: 5)
            let due = throttle.shouldFlushPeriodic(at: start + .seconds(seconds))
            if due {
                try await positions.flushOutbox(to: shared)
            }

            #expect(await positions.latest(bookFileID: 5)?.location == loc)
            if seconds == 5 || seconds == 35 {
                #expect(due)
                #expect(await positions.outboxCount() == 0)
            } else {
                #expect(!due)
                #expect(await positions.outboxCount() == 1)
            }
        }
        #expect(pushes().count == 2)

        // Immediate stop/pause at 40s flushes at once and resets the throttle window.
        let pausedAt = location(seconds: 40)
        try await positions.record(pausedAt, bookFileID: 5, bookID: 5)
        throttle.flushed(at: start + .seconds(40))
        try await positions.flushOutbox(to: shared)
        #expect(await positions.outboxCount() == 0)
        #expect(pushes().count == 3)
        let lastFileProgress = try #require(pushes().last?.json?["fileProgress"] as? [String: any Sendable])
        #expect(lastFileProgress["positionData"] as? String == "40000")

        // Resuming and ticking at 45s updates local Position and Outbox without flushing.
        let resumedAt = location(seconds: 45)
        try await positions.record(resumedAt, bookFileID: 5, bookID: 5)
        let dueAfterResume = throttle.shouldFlushPeriodic(at: start + .seconds(45))
        #expect(!dueAfterResume)
        #expect(await positions.latest(bookFileID: 5)?.location == resumedAt)
        #expect(await positions.outboxCount() == 1)
        #expect(pushes().count == 3)
    }
}
