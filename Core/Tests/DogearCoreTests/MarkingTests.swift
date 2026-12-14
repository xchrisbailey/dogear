import DogearCore
import Foundation
import Testing

/// Marking a Book finished or unread: what the shelf and the catalog card offer, and the call
/// that sets it on the Server.
struct MarkingTests {
    private let epub = BookFile(id: 1, format: .epub, isSupported: true)
    private let audiobook = BookFile(id: 2, format: .audiobook, isSupported: true)

    private func book(files: [BookFile]) -> Book {
        Book(id: 1, title: "Book", authors: [], files: files, primaryFileID: nil, ebookCover: nil, audiobookCover: nil)
    }

    // MARK: What the shelf and the card offer

    /// Finished switches to Unread, since the same button undoes it. Until then the Book is marked
    /// finished, or listened for a Book with nothing to read.
    @Test func aBookOffersFinishedOrListenedUntilItIsFinishedThenUnread() {
        #expect(book(files: [epub]).mark(showing: .untouched) == .finished)
        #expect(book(files: [audiobook]).mark(showing: .untouched) == .listened)
        // A Book with both was read as much as listened to.
        #expect(book(files: [epub, audiobook]).mark(showing: .untouched) == .finished)
        #expect(book(files: [epub]).mark(showing: .inProgress) == .unread)
        #expect(book(files: [audiobook]).mark(showing: .finished) == .unread)
        #expect(book(files: [epub]).mark(showing: .finished) == .unread)
    }

    @Test func eachMarkSetsTheReadingStatusItNames() {
        #expect(ReadingMark.finished.status == .read)
        #expect(ReadingMark.listened.status == .read)
        #expect(ReadingMark.unread.status == .unread)
        #expect(ReadingMark.finished.name == "Mark as Finished")
        #expect(ReadingMark.listened.name == "Mark as Listened")
        #expect(ReadingMark.unread.name == "Mark as Unread")
    }
}
