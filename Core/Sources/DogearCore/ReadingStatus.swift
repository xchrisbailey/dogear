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

extension ShelfState {
    /// Only a Book in progress shows how far in it is: a finished one says so instead, and an
    /// untouched one has nothing to show.
    public var showsProgress: Bool { self == .inProgress }
}

/// A mark made on the device that the Server hasn't accepted yet: the reader set the Book
/// finished or unread, and the device holds it until it can send it. At most one per Book, and a
/// Position recorded after it cancels it.
public struct QueuedMark: Codable, Sendable, Equatable {
    public var bookID: Int
    public var status: ReadingStatus
    /// The Reading status the Server will hold once this device's queued Positions arrive, which it
    /// must still hold for the mark to be sent: another client may have read or marked the Book
    /// since. nil when it will have none.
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
    /// A Position the Server will see, newer than its `lastReadTime`, decides as the Server would
    /// once it arrives: Read at 99.5 % or more, Reading above 0.1 %, so a Book finished offline
    /// recedes at once, and one read on after being marked finished gains its ribbon back. At 0.1 %
    /// or below, when the Server has read more recently, or when the reader marked the Book after
    /// that reading, its Reading status stands. A queued mark is another such action: the later of
    /// it and the newest Position decides, and the Server's later reading outranks both.
    public func shelfState(including positions: [Position], mark: QueuedMark? = nil) -> ShelfState {
        let local = newestSharedPosition(including: positions)
        if let mark, queuedMarkDecides(mark, than: local) { return mark.status.shelfState }
        guard let local, serverReadBefore(local.recordedAt),
              markedAt.map({ $0 < local.recordedAt }) ?? true,
              let predicted = ShelfState(throughBook: local.location.throughBook)
        else { return shelfState }
        return predicted
    }

    /// Grimmory's exact Reading status, as the catalog card shows it, which follows a queued mark
    /// the shelf follows; a Book with none is "Not started".
    public func readingStatusName(showing mark: QueuedMark? = nil, including positions: [Position] = []) -> String {
        guard let mark, queuedMarkDecides(mark, than: newestSharedPosition(including: positions)) else {
            return (readStatus ?? .unread).name
        }
        return mark.status.name
    }

    /// The Reading status the Server will hold once this device's unsent reading arrives, which is
    /// the one a queued mark is compared against at the flush: Read at 99.5 % or more, Reading
    /// above 0.1 %, and otherwise the Server's own status.
    public func predictedStatus(including positions: [Position]) -> ReadingStatus? {
        guard let local = newestSharedPosition(including: positions), serverReadBefore(local.recordedAt),
              let predicted = ShelfState(throughBook: local.location.throughBook)
        else { return readStatus }
        return predicted == .finished ? .read : .reading
    }

    /// The newest Position in the Book's Book files that the Server will see: one the reader moved
    /// to, in a spot it can keep. Landing on opening is where they already were, and an EPUB
    /// Position without a CFI stays on the device, so neither is reading the Server acts on.
    func newestSharedPosition(including positions: [Position]) -> Position? {
        let ids = Set(files.map(\.id))
        return positions
            .filter { ids.contains($0.bookFileID) && $0.isShared && $0.location.canBeShared }
            .max { $0.recordedAt < $1.recordedAt }
    }

    /// Whether a mark not sent yet is the later word on the Book. A mark made at the same moment as
    /// a Position counts as later, the reader having read and then marked the Book.
    private func queuedMarkDecides(_ mark: QueuedMark, than local: Position?) -> Bool {
        local.map({ $0.recordedAt <= mark.madeAt }) ?? true
            && serverReadBefore(mark.madeAt)
            && markedAt.map({ $0 <= mark.madeAt }) ?? true
    }

    /// Whether `date` is later than the reading the Server knows of, so that a save at it is what
    /// the Server takes in after that reading.
    private func serverReadBefore(_ date: Date) -> Bool { serverLastRead.map { $0 < date } ?? true }

    /// The marks the card's buttons and the shelf's VoiceOver actions offer, in the order they're
    /// shown: a Book not finished is marked finished, one in progress is also marked unread, and a
    /// finished one only unread.
    public func marks(showing shelfState: ShelfState) -> [ReadingMark] {
        switch shelfState {
        case .untouched: [finishedMark]
        case .inProgress: [finishedMark, .unread]
        case .finished: [.unread]
        }
    }

    /// What the shelf calls a finished Book where it's shown: a cassette and a row under Audiobooks
    /// say "Listened", since that's how the Book was finished there. Under All a Book with both is
    /// read first, so only one with nothing to read is "Listened".
    public func finishedWord(showing kind: BookKind = .all) -> String {
        switch kind {
        case .ebooks: "Finished"
        case .audiobooks: "Listened"
        case .all: isListened ? "Listened" : "Finished"
        }
    }

    /// The mark that finishes the Book, as the reader who took it in: listening only when there's
    /// nothing to read.
    private var finishedMark: ReadingMark { isListened ? .listened : .finished }

    /// Whether finishing the Book means listening to it, since there's nothing to read.
    private var isListened: Bool {
        !files.isEmpty && !files.contains { $0.format != .audiobook }
    }
}
