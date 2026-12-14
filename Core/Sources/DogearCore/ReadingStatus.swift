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

extension Book {
    /// How the shelf shows the Book, as the Server last saw it.
    public var shelfState: ShelfState { readStatus?.shelfState ?? .untouched }

    /// Grimmory's exact Reading status, as the catalog card shows it; a Book with none is "Not started".
    public var readingStatusName: String { (readStatus ?? .unread).name }

    /// How the shelf shows the Book, given the Positions recorded here. One newer than the Server's
    /// `lastReadTime` decides as the Server would once it arrives: Read at 99.5 % or more, Reading
    /// above 0.1 %, so a Book finished offline recedes at once, and one read on after being marked
    /// finished gains its ribbon back. At 0.1 % or below, when the Server has read more recently,
    /// or when the reader marked the Book after that reading, its Reading status stands.
    public func shelfState(including positions: [Position]) -> ShelfState {
        guard let local = newestPosition(including: positions),
              serverLastRead.map({ $0 <= local.recordedAt }) ?? true,
              markedAt.map({ $0 < local.recordedAt }) ?? true,
              let predicted = ShelfState(throughBook: local.location.throughBook)
        else { return shelfState }
        return predicted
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
}
