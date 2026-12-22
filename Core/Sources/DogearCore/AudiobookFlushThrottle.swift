/// Throttles how often continuous audiobook playback flushes the Outbox to the Server.
///
/// Local Positions and the Outbox still update on every tick so a crash or backgrounding never
/// loses listening time, while the Server receives Shared positions at a calmer pace (still
/// catching an expired access token promptly). User-initiated and lifecycle transitions flush at
/// once and reset the window.
public struct AudiobookFlushThrottle: Sendable, Equatable {
    public static let standardInterval: Duration = .seconds(30)

    public let interval: Duration
    private var lastFlush: ContinuousClock.Instant?

    public init(interval: Duration = Self.standardInterval) {
        self.interval = interval
    }

    /// Whether a periodic playback tick at `now` should flush the Outbox. When true, records `now`
    /// as the latest flush so following ticks wait `interval`.
    public mutating func shouldFlushPeriodic(at now: ContinuousClock.Instant) -> Bool {
        if let lastFlush, lastFlush.duration(to: now) < interval {
            return false
        }
        lastFlush = now
        return true
    }

    /// Records an immediate flush (pause, seek, failure, close) so the next periodic tick waits a
    /// full `interval`.
    public mutating func flushed(at now: ContinuousClock.Instant) {
        lastFlush = now
    }
}
