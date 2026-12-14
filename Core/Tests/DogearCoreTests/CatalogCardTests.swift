import DogearCore
import Foundation
import Testing

/// The catalog card: the Book's exact Reading status, and a line per format the reader has started.
struct CatalogCardTests {
    /// The ticket's list of names: all eight, with "Not started" for Unread, Unset or no status.
    @Test(arguments: [
        ("UNREAD", "Not started"),
        ("UNSET", "Not started"),
        ("READING", "Reading"),
        ("RE_READING", "Re-reading"),
        ("READ", "Finished"),
        ("PARTIALLY_READ", "Partially read"),
        ("PAUSED", "Paused"),
        ("ABANDONED", "Abandoned"),
        ("WONT_READ", "Won't read"),
    ])
    func theCardNamesEveryReadingStatus(value: String, name: String) throws {
        let status = try #require(ReadingStatus(rawValue: value))

        #expect(status.name == name)
    }

    @Test func aBookWithNoReadingStatusHasNotStarted() {
        #expect(book().readingStatusName == "Not started")
        #expect(book(readStatus: .paused).readingStatusName == "Paused")
    }

    private func book(files: [BookFile] = [], readStatus: ReadingStatus? = nil) -> Book {
        Book(
            id: 1, title: "Book", authors: [], files: files, primaryFileID: nil,
            ebookCover: nil, audiobookCover: nil, readStatus: readStatus
        )
    }
}
