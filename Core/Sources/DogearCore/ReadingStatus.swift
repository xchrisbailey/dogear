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

/// How the Library groups a Book on the shelf: finished Books recede, Books in progress carry the
/// ribbon and progress bar, and untouched Books stay plain.
public enum ShelfState: Sendable, Hashable, CaseIterable {
    case untouched
    case inProgress
    case finished
}

extension Book {
    /// How the shelf shows the Book.
    public var shelfState: ShelfState { readStatus?.shelfState ?? .untouched }

    /// Grimmory's exact Reading status, as the catalog card shows it; a Book with none is "Not started".
    public var readingStatusName: String { (readStatus ?? .unread).name }

    /// How a finished Book is said: "Listened" only when it has nothing to read.
    public var finishedWord: String {
        files.contains { $0.format != .audiobook } || files.isEmpty ? "Finished" : "Listened"
    }
}
