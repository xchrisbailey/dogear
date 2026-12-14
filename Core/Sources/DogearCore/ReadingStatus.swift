import Foundation

/// Grimmory's per-Book Reading status: the reader's relationship with a Book, as the Server
/// records it. The Server works it out from Positions, and the reader can set it by hand.
public enum ReadingStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case unread = "UNREAD"
    case reading = "READING"
    case reReading = "RE_READING"
    case read = "READ"
    case partiallyRead = "PARTIALLY_READ"
    case paused = "PAUSED"
    case wontRead = "WONT_READ"
    case abandoned = "ABANDONED"
    case unset = "UNSET"

    /// How the Library groups it on the shelf.
    public var shelfState: ShelfState {
        switch self {
        case .read: .finished
        case .reading, .reReading, .paused, .partiallyRead: .inProgress
        case .unread, .unset, .wontRead, .abandoned: .untouched
        }
    }
}

/// What marking a Book does, as the catalog card's button and the shelf's VoiceOver action put it:
/// set it finished, say listened for a Book with nothing to read, or set it back to unread.
public enum ReadingMark: Sendable, Hashable {
    case finished
    case listened
    case unread

    /// The Reading status the mark sets.
    public var status: ReadingStatus {
        switch self {
        case .finished, .listened: .read
        case .unread: .unread
        }
    }
}

/// How the Library groups a Book on the shelf: finished Books recede, Books in progress carry the
/// ribbon and progress bar, and untouched Books stay plain.
public enum ShelfState: Sendable, Hashable, CaseIterable {
    case untouched
    case inProgress
    case finished

    /// Grimmory works out a Reading status from a Progress save, by its percent: Read at 99.5 % or
    /// more, Reading above 0.1 %. Below that a save changes nothing. nil when it says nothing.
    init?(throughBook: Double) {
        if throughBook >= Self.finishedThroughBook {
            self = .finished
        } else if throughBook > Self.startedThroughBook {
            self = .inProgress
        } else {
            return nil
        }
    }

    /// The Server's thresholds for a Progress save.
    static let startedThroughBook = 0.001
    static let finishedThroughBook = 0.995
}

/// A mark made on the device that the Server hasn't accepted yet: the reader set the Book
/// finished or unread, and the device holds it until it can send it. At most one per Book, and a
/// Position recorded after it cancels it.
public struct QueuedMark: Codable, Sendable, Equatable {
    public var bookID: Int
    /// The Reading status the reader set.
    public var status: ReadingStatus
    /// The Reading status the Server held when the mark was made, which it must still hold for the
    /// mark to be sent: another client may have read or marked the Book since. nil when it had none.
    public var seen: ReadingStatus?
    /// When the reader made the mark, by the device clock. Reading recorded after it is later still.
    public var madeAt: Date

    public init(bookID: Int, status: ReadingStatus, seen: ReadingStatus?, madeAt: Date) {
        self.bookID = bookID
        self.status = status
        self.seen = seen
        self.madeAt = madeAt
    }
}

extension Book {
    /// How the shelf shows the Book, as the Server last saw it.
    public var shelfState: ShelfState { readStatus?.shelfState ?? .untouched }

    /// How the shelf shows the Book, given the Positions recorded here and a mark not sent yet.
    ///
    /// A Position newer than the Server's `lastReadTime` decides as the Server would once it
    /// arrives: Read at 99.5 % or more, Reading above 0.1 %, so a Book finished offline recedes at
    /// once, and one read on after being marked finished gains its ribbon back. At 0.1 % or below,
    /// when the Server has read more recently, or when the reader marked the Book after that
    /// reading, its Reading status stands. A queued mark is another such action, the later of it
    /// and the newest Position deciding, and the Server's later reading outranking both.
    public func shelfState(including positions: [Position], mark: QueuedMark? = nil) -> ShelfState {
        switch latestReading(including: positions, mark: mark) {
        case .server: shelfState
        // At 0.1 % or below a save changes nothing, so the Reading status stands.
        case let .position(position): ShelfState(throughBook: position.location.throughBook) ?? shelfState
        case let .mark(mark): mark.status.shelfState
        }
    }

    /// Grimmory's exact Reading status, as the catalog card shows it, which follows a queued mark
    /// the shelf follows; a Book with none is "Not started".
    public func readingStatusName(showing mark: QueuedMark? = nil, including positions: [Position] = []) -> String {
        guard case let .mark(mark) = latestReading(including: positions, mark: mark) else {
            return (readStatus ?? .unread).name
        }
        return mark.status.name
    }

    /// The Reading status the Server will hold once this device's unsent Positions arrive, which is
    /// the one a queued mark is compared against at the flush: Read at 99.5 % or more, Reading
    /// above 0.1 %, and otherwise the Server's own status.
    public func predictedStatus(including positions: [Position]) -> ReadingStatus? {
        // Only a Position the Server takes can move its status: an EPUB's without a CFI stays here.
        let ids = Set(files.map(\.id))
        guard let local = positions
                .filter({ ids.contains($0.bookFileID) && $0.location.canBeShared })
                .max(by: { $0.recordedAt < $1.recordedAt }),
              serverLastRead.map({ $0 <= local.recordedAt }) ?? true,
              let predicted = ShelfState(throughBook: local.location.throughBook)
        else { return readStatus }
        return predicted == .finished ? .read : .reading
    }

    /// The mark the catalog card and the shelf's VoiceOver action offer for the Book, as the shelf
    /// shows it: an untouched Book is marked finished (or listened, with nothing to read), and one
    /// finished or in progress is marked unread, the same button undoing it.
    public func mark(showing shelfState: ShelfState) -> ReadingMark {
        guard shelfState == .untouched else { return .unread }
        return isListened ? .listened : .finished
    }

    /// How a finished Book is said: "Listened" only when it has nothing to read.
    public var finishedWord: String { isListened ? "Listened" : "Finished" }

    /// Whether finishing the Book means listening to it, since there's nothing to read.
    private var isListened: Bool {
        !files.isEmpty && !files.contains { $0.format != .audiobook }
    }

    /// The latest word on the Book's Reading status: a mark or a Position here, or else the Server's
    /// own. A Position made at the same moment as a mark is later, since the Server takes it in after.
    private func latestReading(including positions: [Position], mark: QueuedMark?) -> LatestReading {
        var latest: (at: Date, reading: LatestReading)?
        func consider(_ at: Date, _ reading: LatestReading) {
            if latest.map({ $0.at < at }) ?? true { latest = (at, reading) }
        }
        if let local = newestPosition(including: positions) { consider(local.recordedAt, .position(local)) }
        if let mark { consider(mark.madeAt, .mark(mark)) }
        // An accepted mark's status is in `readStatus`, so that reading is the Server's, as is one it saved.
        if let markedAt { consider(markedAt, .server) }
        if let serverLastRead { consider(serverLastRead, .server) }
        return latest?.reading ?? .server
    }
}

/// The latest word on a Book's Reading status.
private enum LatestReading {
    /// The Server's `readStatus`, from its own reading or a mark it accepted.
    case server
    /// A Position recorded on this device.
    case position(Position)
    /// A mark made on this device that the Server hasn't accepted yet.
    case mark(QueuedMark)
}
