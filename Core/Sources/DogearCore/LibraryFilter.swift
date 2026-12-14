import Foundation

/// Which Books the Library shows by their Reading status. Chosen on the search field, and kept
/// on the device for the whole app, in every scope and search.
public enum LibraryFilter: String, Sendable, CaseIterable, Hashable {
    case all
    case notFinished
    case unread
    case inProgress
    case finished

    public static let standard = LibraryFilter.all

    /// From what the device saved. Nothing saved, or a filter an older or newer Dogear knew,
    /// shows the whole Library.
    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .standard
    }

    public var name: String {
        switch self {
        case .all: "All"
        case .notFinished: "Not finished"
        case .unread: "Unread"
        case .inProgress: "In progress"
        case .finished: "Finished"
        }
    }

    /// Whether a Book the shelf shows as `shelfState` belongs under the filter. Abandoned and
    /// Won't read Books look untouched, so only All shows them, unless reading on this device
    /// has since moved the Book on.
    public func includes(_ book: Book, shelfState: ShelfState) -> Bool {
        let isSetAside = book.readStatus == .abandoned || book.readStatus == .wontRead
        switch self {
        case .all:
            return true
        case .finished:
            return shelfState == .finished
        case .inProgress:
            return shelfState == .inProgress
        case .unread:
            return shelfState == .untouched && !isSetAside
        case .notFinished:
            switch shelfState {
            case .finished: return false
            case .inProgress: return true
            case .untouched: return !isSetAside
            }
        }
    }

    /// The Continue shelf is a way back into an unfinished Book, so it hides when the shelf shows
    /// only Books the reader has finished or not started.
    public var showsContinueRows: Bool {
        switch self {
        case .all, .notFinished, .inProgress: true
        case .unread, .finished: false
        }
    }
}
