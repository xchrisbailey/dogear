import DogearCore
import Foundation
import Testing

/// The catalog card: the Book's exact Reading status, and a line per format the reader has started.
struct CatalogCardTests {
    let tokenStore = InMemoryTokenStore()
    let storeURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-catalog-card-\(UUID().uuidString)")
        .appending(path: "Library.store")
    let positionsURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-catalog-card-positions-\(UUID().uuidString)")
        .appending(path: "Positions.store")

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
        #expect(book().readingStatusName() == "Not started")
        #expect(book(readStatus: .paused).readingStatusName() == "Paused")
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

    // MARK: The Read and Listened lines

    @Test func aStartedFormatHasALineAndAnUntouchedOneHasNone() async throws {
        let server = FakeGrimmory()
        server.shelve([mobyDickInEveryFormat, FakeGrimmory.atomicHabits])

        let books = try await signedInLibrary(on: server).refresh()

        #expect(books.map { $0.formatProgress() } == [
            [FormatProgress(kind: .read, throughBook: 0.4), FormatProgress(kind: .listened, throughBook: 0.25)],
            [],
        ])
    }

    @Test func anAudiobookOnlyBookHasOnlyAListenedLine() async throws {
        var hailMary = FakeGrimmory.projectHailMary
        hailMary.replacing = ["\"primaryFileType\": \"AUDIOBOOK\",": """
        "primaryFileType": "AUDIOBOOK",
        "audiobookProgress": {"positionMs": 600000, "trackIndex": 0, "percentage": 25, "updatedAt": "2026-11-19T09:00:00Z"},
        """]
        let server = FakeGrimmory()
        server.shelve([hailMary])

        let book = try #require(try await signedInLibrary(on: server).refresh().first)

        #expect(book.formatProgress() == [FormatProgress(kind: .listened, throughBook: 0.25)])
    }

    /// The ebook read most recently decides the one Read line, here as on the Server.
    @Test func theEbookReadMostRecentlyDecidesTheReadLine() async throws {
        let server = FakeGrimmory()
        server.shelve([mobyDickInEveryFormat])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let clock = TestClock(date("2026-11-19T10:30:00Z"))
        let positions = try positions(at: clock)

        // Between the Server's EPUB and PDF saves, so its newer PDF still decides.
        try await positions.record(.epub(EPUBLocation(href: "OEBPS/ch50.xhtml", throughChapter: 0, throughBook: 0.7)), bookFileID: 31, bookID: 21)
        #expect(book.formatProgress(including: await positions.all()).first == FormatProgress(kind: .read, throughBook: 0.4))

        // Read here since both, so the Position decides.
        clock.advance(by: 5400)
        try await positions.record(.epub(EPUBLocation(href: "OEBPS/ch90.xhtml", throughChapter: 0, throughBook: 0.8)), bookFileID: 31, bookID: 21)

        #expect(book.formatProgress(including: await positions.all()) == [
            FormatProgress(kind: .read, throughBook: 0.8),
            FormatProgress(kind: .listened, throughBook: 0.25),
        ])
    }

    /// ADR 0002: the Server's progress wins when the reader was in the format there more recently.
    @Test func theServersNewerProgressWinsOverAPositionHere() async throws {
        let server = FakeGrimmory()
        server.shelve([mobyDickInEveryFormat])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        // Before all three of the Server's saves.
        let clock = TestClock(date("2026-11-19T08:00:00Z"))
        let positions = try positions(at: clock)
        try await positions.record(.epub(EPUBLocation(href: "OEBPS/ch01.xhtml", throughChapter: 0, throughBook: 0.02)), bookFileID: 31, bookID: 21)
        try await positions.record(.audiobook(AudiobookLocation(trackIndex: 0, milliseconds: 1000, throughBook: 0.01)), bookFileID: 32, bookID: 21)

        #expect(book.formatProgress(including: await positions.all()) == [
            FormatProgress(kind: .read, throughBook: 0.4),
            FormatProgress(kind: .listened, throughBook: 0.25),
        ])
    }

    /// Grimmory counts a format as started only above 0.1 %, so a Book opened at its start, or
    /// listened to for a few seconds, has no line for it.
    @Test func aFormatNotYetStartedHasNoLine() async throws {
        let server = FakeGrimmory()
        server.shelve([mobyDickInEveryFormat])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let clock = TestClock(date("2026-11-19T12:00:00Z"))
        let positions = try positions(at: clock)
        try await positions.record(.audiobook(AudiobookLocation(trackIndex: 0, milliseconds: 0, throughBook: 0)), bookFileID: 32, bookID: 21)

        #expect(book.formatProgress(including: await positions.all()).map(\.kind) == [.read])

        clock.advance(by: 10)
        try await positions.record(.audiobook(AudiobookLocation(trackIndex: 0, milliseconds: 18_000, throughBook: 0.0005)), bookFileID: 32, bookID: 21)

        #expect(book.formatProgress(including: await positions.all()).map(\.kind) == [.read])
    }

    /// A finished Book keeps its lines, since that's where it reopens.
    @Test func aFinishedBookKeepsItsLines() async throws {
        var habits = FakeGrimmory.atomicHabits
        habits.replacing = [
            "\"readStatus\": \"READING\"": "\"readStatus\": \"READ\"",
            "\"readProgress\": 28.1341,": """
            "readProgress": 28.1341,
            "epubProgress": {"cfi": "epubcfi(/6/4!/4/2/1:0)", "href": "OEBPS/ch05.xhtml", "percentage": 99.5, "updatedAt": "2026-11-19T15:34:09Z"},
            """,
        ]
        let server = FakeGrimmory()
        server.shelve([habits])

        let book = try #require(try await signedInLibrary(on: server).refresh().first)

        #expect(book.readingStatusName() == "Finished")
        #expect(book.formatProgress() == [FormatProgress(kind: .read, throughBook: 0.995)])
    }

    @Test func theProgressIsShownAfterRelaunchOffline() async throws {
        let server = FakeGrimmory()
        server.shelve([mobyDickInEveryFormat])
        let online = try await signedInLibrary(on: server).refresh()

        let offline = try library(on: FakeGrimmory(kind: .unreachable))

        #expect(await offline.cachedBooks() == online)
        #expect(await offline.cachedBooks().flatMap { $0.formatProgress() }.map(\.throughBook) == [0.4, 0.25])
    }

    /// A Book cached before Dogear kept this progress must still decode, or the shelf empties.
    @Test func aBookCachedBeforeFormatProgressWasKeptStillDecodes() throws {
        let book = Book(
            id: 1, title: "Book", authors: [], files: [epub], primaryFileID: nil, ebookCover: nil, audiobookCover: nil,
            serverEbookProgress: ServerProgress(throughBook: 0.4, recordedAt: date("2026-11-19T11:00:00Z"))
        )
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(book)) as? [String: Any])
        json.removeValue(forKey: "serverEbookProgress")
        json.removeValue(forKey: "serverAudiobookProgress")

        let decoded = try JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))

        #expect(decoded.serverEbookProgress == nil)
        #expect(decoded.formatProgress().isEmpty)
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
            store: try LibraryStore(url: storeURL),
            positions: Positions(store: try PositionStore(url: positionsURL))
        )
    }

    private let epub = BookFile(id: 1, format: .epub, isSupported: true)

    /// Positions over the store on disk, stamped with `clock`.
    private func positions(at clock: TestClock) throws -> Positions {
        Positions(store: try PositionStore(url: positionsURL), clock: clock)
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
