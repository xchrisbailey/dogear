import DogearCore
import Testing

/// Grimmory's Reading status and how the Library groups it on the shelf.
struct ReadingStatusTests {
    /// The spec's table: Finished is `READ` alone, In progress three values, and everything else
    /// Untouched, Abandoned and Won't read included (only the filter tells those apart).
    @Test(arguments: [
        ("UNREAD", ShelfState.untouched),
        ("READING", ShelfState.inProgress),
        ("RE_READING", ShelfState.inProgress),
        ("READ", ShelfState.finished),
        ("PARTIALLY_READ", ShelfState.inProgress),
        ("PAUSED", ShelfState.inProgress),
        ("WONT_READ", ShelfState.untouched),
        ("ABANDONED", ShelfState.untouched),
        ("UNSET", ShelfState.untouched),
    ])
    func eachReadingStatusGroupsIntoItsShelfState(value: String, shelfState: ShelfState) throws {
        let status = try #require(ReadingStatus(rawValue: value))

        #expect(status.shelfState == shelfState)
    }

    @Test func aBookWithNoReadingStatusIsUntouched() {
        #expect(book(files: [epub]).shelfState == .untouched)
        #expect(Book(id: 1, title: "Book", authors: [], files: [epub], primaryFileID: nil, ebookCover: nil, audiobookCover: nil, readStatus: .read).shelfState == .finished)
    }

    /// A Book with nothing to read was listened to.
    @Test func aFinishedBookSaysWhetherItWasReadOrListenedTo() {
        #expect(book(files: [epub]).finishedWord == "Finished")
        #expect(book(files: [audiobook]).finishedWord == "Listened")
        // A Book with both was read as much as listened to.
        #expect(book(files: [epub, audiobook]).finishedWord == "Finished")
        #expect(book(files: []).finishedWord == "Finished")
    }

    private let epub = BookFile(id: 1, format: .epub, isSupported: true)
    private let audiobook = BookFile(id: 2, format: .audiobook, isSupported: true)

    private func book(files: [BookFile]) -> Book {
        Book(id: 1, title: "Book", authors: [], files: files, primaryFileID: nil, ebookCover: nil, audiobookCover: nil)
    }
}
