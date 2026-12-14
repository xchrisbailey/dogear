import DogearCore
import Foundation
import Testing

/// The catalog card: the Book's exact Reading status, and a line per format the reader has started.
struct CatalogCardTests {
    let tokenStore = InMemoryTokenStore()
    let storeURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-catalog-card-\(UUID().uuidString)")
        .appending(path: "Library.store")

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

    // MARK: The Server's progress in each format

    /// Moby-Dick with a PDF to read beside its EPUB, and the Server's progress in each of the
    /// three formats. The fixture's PDF is supplementary; here it's a Book file.
    private var mobyDickInEveryFormat: FakeGrimmory.ShelvedBook {
        var book = FakeGrimmory.mobyDick
        book.replacing = [
            "\"book\": false": "\"book\": true",
            "\"primaryFileType\": \"EPUB\",": """
            "primaryFileType": "EPUB",
            "epubProgress": {"cfi": "epubcfi(/6/4!/4/2/1:0)", "href": "OEBPS/ch01.xhtml#page_10", "percentage": 20, "updatedAt": "2026-11-19T10:00:00Z"},
            "pdfProgress": {"page": 100, "percentage": 40, "updatedAt": "2026-11-19T11:00:00Z"},
            "audiobookProgress": {"positionMs": 600000, "trackIndex": 0, "percentage": 25, "updatedAt": "2026-11-19T09:00:00Z"},
            """,
        ]
        return book
    }

    @Test func theDetailsProgressIsKeptForEachFormat() async throws {
        let server = FakeGrimmory()
        server.shelve([mobyDickInEveryFormat, FakeGrimmory.atomicHabits])

        let books = try await signedInLibrary(on: server).refresh()

        // The newer of the Server's EPUB and PDF objects is the Book's ebook progress.
        #expect(books.map(\.serverEbookProgress) == [
            ServerProgress(throughBook: 0.4, recordedAt: date("2026-11-19T11:00:00Z")),
            // Atomic Habits' detail carries no per-format objects.
            nil,
        ])
        #expect(books.map(\.serverAudiobookProgress) == [
            ServerProgress(throughBook: 0.25, recordedAt: date("2026-11-19T09:00:00Z")),
            nil,
        ])
    }

    // MARK: Helpers

    /// Signs in to `server`, then opens the Library as the app would after launch.
    private func signedInLibrary(on server: FakeGrimmory) async throws -> Library {
        let account = Account(urlSession: server.session, tokenStore: tokenStore)
        _ = try await account.signIn(address: FakeGrimmory.address, username: "reader", password: "correct horse")
        return try library(on: server)
    }

    /// A Library using whatever Session is already stored, like a relaunch.
    private func library(on server: FakeGrimmory) throws -> Library {
        Library(
            account: Account(urlSession: server.session, tokenStore: tokenStore),
            store: try LibraryStore(url: storeURL)
        )
    }

    /// A time from a fixture or the fake Server's ISO 8601.
    private func date(_ text: String) -> Date {
        try! Date(text, strategy: .iso8601)
    }

    private func book(files: [BookFile] = [], readStatus: ReadingStatus? = nil) -> Book {
        Book(
            id: 1, title: "Book", authors: [], files: files, primaryFileID: nil,
            ebookCover: nil, audiobookCover: nil, readStatus: readStatus
        )
    }
}
