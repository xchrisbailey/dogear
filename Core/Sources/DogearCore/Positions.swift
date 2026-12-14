import Foundation
import SwiftData

/// The reader's Positions, saved on the device the moment they change so a crash never loses a
/// place, and the Outbox of those the Server hasn't accepted yet.
public actor Positions {
    private let cache: PositionCache
    private let clock: any WallClock
    private var flushing: Task<Result<Void, RequestError>, Never>?
    private var flushingMarks: Task<Result<[QueuedMark], RequestError>, Never>?
    private var observers: [UUID: AsyncStream<Int>.Continuation] = [:]
    private var changeObservers: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// The last Position this device pushed, by Book file. The Server stamps a push with its own,
    /// later time, so the Shared position it hands back looks like newer reading elsewhere; this
    /// tells the reader's own reading apart from someone else's (ADR 0002).
    private var lastPushed: [Int: Position.Location] = [:]
    /// Bumped by `forget()`, so a catch-up or flush already waiting on the Server for the
    /// signed-out account can't put its Shared position back on the device.
    private var generation = 0

    public init(store: PositionStore, clock: any WallClock = SystemClock()) {
        cache = PositionCache(modelContainer: store.container)
        self.clock = clock
    }

    /// Saves `location` as the latest Position in the Book file, stamped with the device time,
    /// and adds it to the Outbox. Every format records its Positions through here.
    ///
    /// An EPUB Position without a CFI stays on the device: the Server keeps an EPUB's Shared
    /// position only with one, so sharing it would erase the place other devices open at.
    ///
    /// A Position the Server will receive cancels a mark queued before it, in the same save: the
    /// Server works the Reading status out from this Position, which is the later word on the Book.
    @discardableResult
    public func record(_ location: Position.Location, bookFileID: Int, bookID: Int) async throws -> Position {
        let position = Position(bookFileID: bookFileID, location: location, recordedAt: clock.now())
        try await cache.save(position, outboxBookID: location.canBeShared ? bookID : nil)
        await announceOutboxCount()
        announceChange()
        return position
    }

    /// Saves where the reader landed on opening a Book file, without adding it to the Outbox:
    /// it's where they already were, here or elsewhere, so it cancels no mark and decides no
    /// Reading status.
    @discardableResult
    public func recordLanding(_ location: Position.Location, bookFileID: Int) async throws -> Position {
        let position = Position(bookFileID: bookFileID, location: location, recordedAt: clock.now(), isShared: false)
        try await cache.save(position, outboxBookID: nil)
        announceChange()
        return position
    }

    /// Holds a mark made here until the Server can take it. At most one per Book: a newer mark
    /// replaces the older, since only the latest word on the Book matters.
    ///
    /// The mark is stamped here rather than by the caller, so it's ordered against `record`: a
    /// Position saved after it must cancel it, and one saved before must not.
    ///
    /// A store that can't be written loses the mark, as an Outbox entry it can't remove is lost
    /// with it; the shelf has already shown the mark, and the next refresh shows the Server's.
    public func queue(_ status: ReadingStatus, of bookID: Int, seen: ReadingStatus?) async {
        let mark = QueuedMark(bookID: bookID, status: status, seen: seen, madeAt: clock.now())
        try? await cache.saveMark(mark)
        announceChange()
    }

    /// The marks waiting for the Server, oldest first.
    public func queuedMarks() async -> [QueuedMark] {
        await cache.marks()
    }

    public func queuedMark(bookID: Int) async -> QueuedMark? {
        await cache.mark(bookID: bookID)
    }

    /// Drops a queued mark the Server has since taken another way, such as a mark made online.
    public func dropQueuedMark(bookID: Int) async {
        try? await cache.removeMark(bookID: bookID)
        announceChange()
    }

    /// Sends the queued marks, oldest first, and returns the ones the Server accepted. Call it after
    /// `flushOutbox`, never before: each Position it sends moves the Book's Reading status, which is
    /// what a mark is compared against.
    ///
    /// A mark waits while its Book still has Positions in the Outbox, and goes only if the Server's
    /// Reading status still matches the one seen when it was made. A mark it has moved on from is
    /// dropped, as is one for a Book that's gone or out of reach, since neither can ever be accepted.
    /// Offline, signed out or rate-limited stops the flush and keeps the rest for next time.
    public func flushMarks(to shared: SharedPositions) async throws(RequestError) -> [QueuedMark] {
        // One flush at a time, so a mark is never sent twice.
        while let flushingMarks { _ = await flushingMarks.value }
        let task = Task { await pushMarks(to: shared) }
        flushingMarks = task
        return try await task.value.get()
    }

    private func pushMarks(to shared: SharedPositions) async -> Result<[QueuedMark], RequestError> {
        defer { flushingMarks = nil }
        let startGeneration = generation
        var accepted: [QueuedMark] = []
        for mark in await cache.marks() {
            guard generation == startGeneration else { return .success([]) }
            // The Positions go first: each save moves the Reading status a mark is compared against,
            // so the Server has to have the reading before the mark arrives.
            if await cache.outbox().contains(where: { $0.bookID == mark.bookID }) { continue }
            do throws(RequestError) {
                let held = try await shared.progress(bookID: mark.bookID)
                guard generation == startGeneration else { return .success([]) }
                guard held.status == mark.seen else {
                    // The Book has moved on since the mark was made: another client read or marked it.
                    try? await cache.removeMark(bookID: mark.bookID)
                    continue
                }
                try await shared.mark(mark.status, of: mark.bookID)
                guard generation == startGeneration else { return .success([]) }
                try? await cache.removeMark(bookID: mark.bookID)
                accepted.append(mark)
            } catch .notFound, .forbidden {
                guard generation == startGeneration else { return .success([]) }
                // The Book is gone or out of the reader's reach, so retrying can never succeed.
                try? await cache.removeMark(bookID: mark.bookID)
            } catch {
                switch error {
                case .unreachable, .signedOut, .needsSignIn, .rateLimited:
                    // The next mark would fail the same way, so they all wait for the next flush.
                    return .failure(error)
                default:
                    // A refusal of this mark (a 4xx such as 400) or a reply Dogear can't read. Either
                    // is about this mark alone, so the marks after it still go, and it waits for the
                    // next flush rather than being lost: only a gone Book is dropped, above.
                    continue
                }
            }
        }
        return .success(accepted)
    }

    /// The Shared position to move an open reader or player to, when it's reading done elsewhere
    /// since the latest Position here (ADR 0002). It's adopted as the latest here and any Outbox
    /// entry for the Book file, now Stale, is dropped. nil when the reading here is as new, or the
    /// Shared position is the one this device sent, which the Server stamps with its later time.
    public func catchUp(
        _ format: BookFile.Format, bookID: Int, bookFileID: Int, from shared: SharedPositions
    ) async throws(RequestError) -> Position? {
        let startGeneration = generation
        guard let newer = try await shared.latest(format, bookID: bookID, bookFileID: bookFileID) else { return nil }
        let local = await cache.position(bookFileID: bookFileID)
        guard generation == startGeneration else { return nil }
        if let local {
            // As new here, or the same spot; and a Shared position this device pushed isn't reading
            // elsewhere, even though the Server stamped it later.
            guard local.recordedAt < newer.recordedAt, !local.location.isSameSpot(as: newer.location),
                  isReadingElsewhere(newer, than: local)
            else { return nil }
        }
        try? await cache.adopt(newer)
        lastPushed[bookFileID] = nil
        await announceOutboxCount()
        announceChange()
        return newer
    }

    /// Whether the Server's `newer` Position is reading done elsewhere, rather than a Position
    /// this device pushed that the Server stamped with its own, later time. Reading `position`'s
    /// Book file on while its push was out leaves the Outbox holding a Position newer than the
    /// stamp, which would otherwise look Stale and be dropped (ADR 0002).
    private func isReadingElsewhere(_ newer: Position, than position: Position) -> Bool {
        lastPushed[position.bookFileID]?.isSameSpot(as: newer.location) != true
            && !newer.location.isSameSpot(as: position.location)
    }

    public func latest(bookFileID: Int) async -> Position? {
        await cache.position(bookFileID: bookFileID)
    }

    /// The latest Position in every Book file read on this device.
    public func all() async -> [Position] {
        await cache.positions()
    }

    /// Yields whenever a Position is recorded, adopted from the Server or forgotten.
    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let id = UUID()
        changeObservers[id] = continuation
        continuation.onTermination = { _ in Task { await self.removeChangeObserver(id) } }
        return stream
    }

    private func removeChangeObserver(_ id: UUID) {
        changeObservers[id] = nil
    }

    private func announceChange() {
        for observer in changeObservers.values { observer.yield() }
    }

    /// How many Positions are waiting for the Server.
    public func outboxCount() async -> Int {
        await cache.outbox().count
    }

    /// The Outbox count now, then every time it changes.
    public func outboxCountUpdates() async -> AsyncStream<Int> {
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        let id = UUID()
        observers[id] = continuation
        continuation.yield(await outboxCount())
        continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    private func announceOutboxCount() async {
        let count = await outboxCount()
        for observer in observers.values { observer.yield(count) }
    }

    /// Pushes the Outbox to the Server, oldest first. Entries stay until the Server accepts them,
    /// so an unreachable Server or an expired sign-in just leaves them for the next flush. An entry
    /// for a Book that's gone or out of the reader's reach is dropped, since it can never be accepted.
    public func flushOutbox(to shared: SharedPositions) async throws(RequestError) {
        // One flush at a time, so an entry is never pushed twice. One already running may have
        // started before the latest Position was recorded, so this one runs after it.
        while let flushing { _ = await flushing.value }
        let task = Task { await flush(to: shared) }
        flushing = task
        try await task.value.get()
    }

    private func flush(to shared: SharedPositions) async -> Result<Void, RequestError> {
        defer { flushing = nil }
        let result = await pushOutbox(to: shared)
        await announceOutboxCount()
        return result
    }

    private func pushOutbox(to shared: SharedPositions) async -> Result<Void, RequestError> {
        let startGeneration = generation
        // Fetched once per Book before any of its entries are pushed: each push moves the Book's
        // `lastReadTime`, which would make its other Book files' entries look stale.
        var progress: [Int: SharedPositions.Progress] = [:]
        for entry in await cache.outbox() {
            guard generation == startGeneration else { return .success(()) }
            let position = entry.position
            do throws(RequestError) {
                let held: SharedPositions.Progress
                if let fetched = progress[entry.bookID] {
                    held = fetched
                } else {
                    held = try await shared.progress(bookID: entry.bookID)
                    progress[entry.bookID] = held
                }
                guard generation == startGeneration else { return .success(()) }
                if let newer = held.position(position.location.format, bookFileID: position.bookFileID),
                   newer.recordedAt > position.recordedAt, isReadingElsewhere(newer, than: position) {
                    // A Stale entry (ADR 0002): newer reading happened elsewhere, so that's where the reader is.
                    try? await cache.adopt(newer, replacing: position)
                    lastPushed[position.bookFileID] = nil
                    announceChange()
                    continue
                }
                try await shared.push(position, bookID: entry.bookID)
                guard generation == startGeneration else { return .success(()) }
                lastPushed[position.bookFileID] = position.location
                try? await cache.removeFromOutbox(position)
            } catch .notFound, .forbidden {
                guard generation == startGeneration else { return .success(()) }
                // The Book is gone or out of the reader's reach, so retrying can never succeed.
                // The Position stays on the device.
                try? await cache.removeFromOutbox(position)
            } catch {
                // Offline, signed out or rate-limited: the rest would fail the same way.
                return .failure(error)
            }
        }
        return .success(())
    }

    /// Drops every Position, the Outbox and the queued marks, so the next account or Server starts
    /// clean. The caller warns about work still waiting first.
    public func forget() async {
        // Work already waiting on the Server answers for the account that's signing out, so it
        // must not write to the cleared store when it returns.
        generation += 1
        lastPushed.removeAll()
        try? await cache.clear()
        await announceOutboxCount()
        announceChange()
    }
}

/// The on-device store for Positions and the Outbox, in Application Support so iOS doesn't purge it.
public struct PositionStore: Sendable {
    let container: ModelContainer

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        container = try ModelContainer(
            for: StoredPosition.self, OutboxEntry.self, QueuedMarkEntry.self, configurations: ModelConfiguration(url: url)
        )
    }

    public static func onDevice() throws -> PositionStore {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return try PositionStore(url: directory.appending(path: "Positions.store"))
    }
}

@Model final class StoredPosition {
    @Attribute(.unique) var bookFileID: Int
    var payload: Data

    init(bookFileID: Int, payload: Data) {
        self.bookFileID = bookFileID
        self.payload = payload
    }
}

/// One per Book file: only the newest unsent Position matters, since newest wins (ADR 0002).
@Model final class OutboxEntry {
    @Attribute(.unique) var bookFileID: Int
    var bookID: Int
    var recordedAt: Date
    var payload: Data

    init(bookFileID: Int, bookID: Int, recordedAt: Date, payload: Data) {
        self.bookFileID = bookFileID
        self.bookID = bookID
        self.recordedAt = recordedAt
        self.payload = payload
    }
}

/// One per Book: only the newest mark matters, since it's the later word on the Book.
@Model final class QueuedMarkEntry {
    @Attribute(.unique) var bookID: Int
    var status: String
    var seen: String?
    var madeAt: Date

    init(bookID: Int, status: String, seen: String?, madeAt: Date) {
        self.bookID = bookID
        self.status = status
        self.seen = seen
        self.madeAt = madeAt
    }
}

struct WaitingPosition: Sendable {
    var bookID: Int
    var position: Position
}

@ModelActor actor PositionCache {
    func position(bookFileID: Int) -> Position? {
        guard let stored = stored(bookFileID) else { return nil }
        return try? JSONDecoder().decode(Position.self, from: stored.payload)
    }

    func positions() -> [Position] {
        ((try? modelContext.fetch(FetchDescriptor<StoredPosition>())) ?? []).compactMap {
            try? JSONDecoder().decode(Position.self, from: $0.payload)
        }
    }

    /// Saves the latest Position and, with `outboxBookID`, its Outbox entry in one transaction,
    /// so a crash can't leave one without the other.
    func save(_ position: Position, outboxBookID: Int?) throws {
        let payload = try JSONEncoder().encode(position)
        if let stored = stored(position.bookFileID) {
            stored.payload = payload
        } else {
            modelContext.insert(StoredPosition(bookFileID: position.bookFileID, payload: payload))
        }
        if let bookID = outboxBookID {
            if let entry = entry(position.bookFileID) {
                entry.bookID = bookID
                entry.recordedAt = position.recordedAt
                entry.payload = payload
            } else {
                modelContext.insert(OutboxEntry(
                    bookFileID: position.bookFileID, bookID: bookID, recordedAt: position.recordedAt, payload: payload
                ))
            }
            // The Server works the Reading status out from this save, so a mark made before it is
            // no longer the later word on the Book.
            if let mark = markEntry(bookID), mark.madeAt < position.recordedAt {
                modelContext.delete(mark)
            }
        }
        try modelContext.save()
    }

    /// Oldest first, the order the reading happened in.
    func outbox() -> [WaitingPosition] {
        let descriptor = FetchDescriptor<OutboxEntry>(sortBy: [SortDescriptor(\.recordedAt)])
        return ((try? modelContext.fetch(descriptor)) ?? []).compactMap { entry in
            guard let position = try? JSONDecoder().decode(Position.self, from: entry.payload) else { return nil }
            return WaitingPosition(bookID: entry.bookID, position: position)
        }
    }

    /// Removes `position` from the Outbox, accepted or refused for good, unless newer reading
    /// replaced it while it was in flight.
    func removeFromOutbox(_ position: Position) throws {
        guard let entry = entry(position.bookFileID), entry.recordedAt == position.recordedAt else { return }
        modelContext.delete(entry)
        try modelContext.save()
    }

    /// Drops the Stale entry `stale` and takes the Server's `newer` Position as the latest,
    /// unless reading on this device since then is newer still.
    func adopt(_ newer: Position, replacing stale: Position) throws {
        if let entry = entry(stale.bookFileID), entry.recordedAt == stale.recordedAt {
            modelContext.delete(entry)
        }
        let local = position(bookFileID: newer.bookFileID)
        if local.map({ $0.recordedAt < newer.recordedAt }) ?? true {
            let payload = try JSONEncoder().encode(newer)
            if let stored = stored(newer.bookFileID) {
                stored.payload = payload
            } else {
                modelContext.insert(StoredPosition(bookFileID: newer.bookFileID, payload: payload))
            }
        }
        try modelContext.save()
    }

    /// Takes the Server's `newer` Position as the latest, dropping the Book file's Outbox entry
    /// if it was recorded before it.
    func adopt(_ newer: Position) throws {
        if let entry = entry(newer.bookFileID), entry.recordedAt < newer.recordedAt {
            modelContext.delete(entry)
        }
        let payload = try JSONEncoder().encode(newer)
        if let stored = stored(newer.bookFileID) {
            stored.payload = payload
        } else {
            modelContext.insert(StoredPosition(bookFileID: newer.bookFileID, payload: payload))
        }
        try modelContext.save()
    }

    func marks() -> [QueuedMark] {
        let descriptor = FetchDescriptor<QueuedMarkEntry>(sortBy: [SortDescriptor(\.madeAt)])
        return ((try? modelContext.fetch(descriptor)) ?? []).compactMap { entry in
            guard let status = ReadingStatus(rawValue: entry.status) else { return nil }
            return QueuedMark(
                bookID: entry.bookID, status: status,
                seen: entry.seen.flatMap(ReadingStatus.init(rawValue:)), madeAt: entry.madeAt
            )
        }
    }

    func mark(bookID: Int) -> QueuedMark? {
        marks().first { $0.bookID == bookID }
    }

    func saveMark(_ mark: QueuedMark) throws {
        if let entry = markEntry(mark.bookID) {
            entry.status = mark.status.rawValue
            entry.seen = mark.seen?.rawValue
            entry.madeAt = mark.madeAt
        } else {
            modelContext.insert(QueuedMarkEntry(
                bookID: mark.bookID, status: mark.status.rawValue, seen: mark.seen?.rawValue, madeAt: mark.madeAt
            ))
        }
        try modelContext.save()
    }

    func removeMark(bookID: Int) throws {
        guard let entry = markEntry(bookID) else { return }
        modelContext.delete(entry)
        try modelContext.save()
    }

    func clear() throws {
        try modelContext.delete(model: StoredPosition.self)
        try modelContext.delete(model: OutboxEntry.self)
        try modelContext.delete(model: QueuedMarkEntry.self)
        try modelContext.save()
    }

    private func stored(_ bookFileID: Int) -> StoredPosition? {
        var descriptor = FetchDescriptor<StoredPosition>(predicate: #Predicate { $0.bookFileID == bookFileID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func markEntry(_ bookID: Int) -> QueuedMarkEntry? {
        var descriptor = FetchDescriptor<QueuedMarkEntry>(predicate: #Predicate { $0.bookID == bookID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }

    private func entry(_ bookFileID: Int) -> OutboxEntry? {
        var descriptor = FetchDescriptor<OutboxEntry>(predicate: #Predicate { $0.bookFileID == bookFileID })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first
    }
}
