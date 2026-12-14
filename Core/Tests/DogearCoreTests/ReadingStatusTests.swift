import DogearCore
import Foundation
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

    // MARK: A mark made here

    /// A mark made on the device is the later word on the Book, so the shelf follows it until a
    /// Position recorded after it takes over.
    @Test func aMarkMadeHereDecidesTheShelfOverEarlierReading() {
        let book = marked(.read, readingAt: nil)
        let earlier = position(0.4, at: Self.beforeTheServerRead)
        let later = position(0.4, at: Self.afterTheServerRead)

        #expect(book.shelfState(including: [earlier], mark: .read(at: Self.markMade)) == .finished)
        #expect(book.shelfState(including: [earlier, later], mark: .read(at: Self.markMade)) == .inProgress)
        #expect(book.shelfState(including: [earlier], mark: .unread(at: Self.markMade)) == .untouched)
    }

    /// Reading on after the mark is what the Server would take in after it, so the ribbon comes back.
    @Test func readingAfterAMarkTakesTheShelfBack() {
        let book = marked(.read, readingAt: nil)

        #expect(book.shelfState(including: [position(0.998, at: Self.afterTheServerRead)], mark: .read(at: Self.beforeTheServerRead)) == .finished)
        #expect(book.shelfState(including: [position(0.4, at: Self.afterTheServerRead)], mark: .read(at: Self.beforeTheServerRead)) == .inProgress)
        #expect(book.shelfState(including: [position(0.4, at: Self.afterTheServerRead)], mark: .unread(at: Self.beforeTheServerRead)) == .inProgress)
    }

    /// A reading elsewhere after the mark is the Server's, so it stands.
    @Test func aServerReadingAfterAMarkOutranksIt() {
        let book = marked(.read, readingAt: Self.afterTheServerRead)

        #expect(book.shelfState(including: [], mark: .unread(at: Self.beforeTheServerRead)) == .finished)
    }

    /// What the Server will hold once this device's unsent reading arrives, which is what a queued
    /// mark compares against.
    @Test func theSeenStatusIsWhatTheServerHoldsOnceThisReadingArrives() {
        let book = marked(.reading, readingAt: Self.serverRead)

        #expect(book.predictedStatus(including: []) == .reading)
        #expect(book.predictedStatus(including: [position(0.998, at: Self.afterTheServerRead)]) == .read)
        #expect(book.predictedStatus(including: [position(0.4, at: Self.afterTheServerRead)]) == .reading)
        // Too small to change the Server's status.
        #expect(book.predictedStatus(including: [position(0.0005, at: Self.afterTheServerRead)]) == .reading)
        // Older than the reading elsewhere, which the Server already saw.
        #expect(book.predictedStatus(including: [position(0.998, at: Self.beforeTheServerRead)]) == .reading)
        // A Book the Server has no progress for.
        #expect(marked(nil, readingAt: nil).predictedStatus(including: []) == nil)
        #expect(marked(nil, readingAt: nil).predictedStatus(including: [position(0.4, at: Self.afterTheServerRead)]) == .reading)
    }

    /// The Server acts on saves only, and landing where the reader already was on opening isn't
    /// one: it neither decides the shelf nor takes it from a mark.
    @Test func landingOnOpeningDecidesNothing() {
        let book = marked(.reading, readingAt: nil)
        let landed = position(0.998, at: Self.afterTheServerRead, isShared: false)

        #expect(book.shelfState(including: [landed]) == .inProgress)
        #expect(book.shelfState(including: [landed], mark: .read(at: Self.beforeTheServerRead)) == .finished)
        #expect(book.predictedStatus(including: [landed]) == .reading)
    }

    /// An EPUB Position without a CFI stays on the device, so the Server works out nothing from it.
    @Test func anEPUBPositionWithoutACFIDecidesNothing() {
        let book = marked(.read, readingAt: Self.serverRead)
        let here = position(0.4, at: Self.afterTheServerRead, cfi: nil)

        #expect(book.shelfState(including: [here]) == .finished)
        #expect(book.shelfState(including: [here], mark: .unread(at: Self.beforeTheServerRead)) == .finished)
        #expect(book.predictedStatus(including: [here]) == .read)
    }

    /// A Position at the Server's own `lastReadTime` is not newer than it, so the Server's Reading
    /// status stands.
    @Test func readingAtTheServersOwnTimeLeavesItsStatusStanding() {
        let book = marked(.reading, readingAt: Self.serverRead)

        #expect(book.shelfState(including: [position(0.998, at: Self.serverRead)]) == .inProgress)
        #expect(book.shelfState(including: [position(0.998, at: Self.serverRead.addingTimeInterval(1))]) == .finished)
        #expect(book.predictedStatus(including: [position(0.998, at: Self.serverRead)]) == .reading)
    }

    /// Only a Book in progress shows how far in it is.
    @Test func onlyABookInProgressShowsItsProgress() {
        #expect(ShelfState.allCases.filter(\.showsProgress) == [.inProgress])
    }

    /// The card's Status line follows the mark the shelf follows.
    @Test func aMarkMadeHereIsTheStatusTheCardShows() {
        let book = marked(.reading, readingAt: nil)

        #expect(book.readingStatusName(showing: .read(at: Self.markMade), including: []) == "Finished")
        #expect(book.readingStatusName(showing: .read(at: Self.markMade), including: [position(0.4, at: Self.afterTheServerRead)]) == "Reading")
        #expect(book.readingStatusName(showing: nil, including: []) == "Reading")
        #expect(marked(nil, readingAt: nil).readingStatusName(showing: nil, including: []) == "Not started")
    }

    /// The web reader's save in the fixtures, which the Server's `lastReadTime` and the test's
    /// marks and readings are placed around.
    static let serverRead = ISO8601DateFormatter().date(from: "2026-11-19T15:34:09Z")!
    static let beforeTheServerRead = serverRead.addingTimeInterval(-100_000)
    static let markMade = serverRead.addingTimeInterval(-50_000)
    static let afterTheServerRead = serverRead.addingTimeInterval(100_000)

    private func position(
        _ throughBook: Double, at date: Date, cfi: String? = "epubcfi(/6/8!/4/2/1:0)", isShared: Bool = true
    ) -> Position {
        Position(
            bookFileID: 4,
            location: .epub(EPUBLocation(href: "OEBPS/ch03.xhtml", throughChapter: 0.2, throughBook: throughBook, cfi: cfi)),
            recordedAt: date, isShared: isShared
        )
    }

    /// A Book as the fixtures serve it: `readStatus` and the web reader's Nov 2026 save.
    private func marked(_ status: ReadingStatus?, readingAt date: Date?) -> Book {
        Book(
            id: 4, title: "Book", authors: [], files: [BookFile(id: 4, format: .epub, isSupported: true)],
            primaryFileID: nil, ebookCover: nil, audiobookCover: nil,
            serverLastRead: date, readStatus: status
        )
    }

    @Test func aBookWithNoReadingStatusIsUntouched() {
        let read = Book(
            id: 1, title: "Book", authors: [], files: [epub], primaryFileID: nil,
            ebookCover: nil, audiobookCover: nil, readStatus: .read
        )

        #expect(book(files: [epub]).shelfState == .untouched)
        #expect(read.shelfState == .finished)
    }

    /// A Book with nothing to read was listened to. Elsewhere the place says which it was: a
    /// cassette and a row under Audiobooks say "Listened", since that's how the Book was finished
    /// there, and a spine or an ebook row says "Finished".
    @Test func aFinishedBookSaysWhetherItWasReadOrListenedTo() {
        #expect(book(files: [epub]).finishedWord(showing: .all) == "Finished")
        #expect(book(files: [audiobook]).finishedWord(showing: .all) == "Listened")
        // A Book with both was read as much as listened to.
        #expect(book(files: [epub, audiobook]).finishedWord(showing: .all) == "Finished")
        #expect(book(files: []).finishedWord(showing: .all) == "Finished")
        #expect(book(files: [audiobook]).finishedWord(showing: .ebooks) == "Finished")
        #expect(book(files: [audiobook]).finishedWord(showing: .audiobooks) == "Listened")
        #expect(book(files: [epub, audiobook]).finishedWord(showing: .audiobooks) == "Listened")
        #expect(book(files: [epub]).finishedWord(showing: .audiobooks) == "Listened")
    }

    private let epub = BookFile(id: 1, format: .epub, isSupported: true)
    private let audiobook = BookFile(id: 2, format: .audiobook, isSupported: true)

    private func book(files: [BookFile]) -> Book {
        Book(id: 1, title: "Book", authors: [], files: files, primaryFileID: nil, ebookCover: nil, audiobookCover: nil)
    }

    // MARK: The Server's status

    let tokenStore = InMemoryTokenStore()
    let storeURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-reading-status-\(UUID().uuidString)")
        .appending(path: "Library.store")
    let positionsURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-reading-status-positions-\(UUID().uuidString)")
        .appending(path: "Positions.store")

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

    /// A Book the fixtures list as `READING`, sent with `readStatus` as the Server would.
    private func shelving(_ readStatus: String, of book: FakeGrimmory.ShelvedBook = FakeGrimmory.atomicHabits) -> FakeGrimmory.ShelvedBook {
        var book = book
        book.replacing = ["\"readStatus\": \"READING\"": "\"readStatus\": \(readStatus)"]
        return book
    }

    @Test(arguments: ["UNREAD", "READING", "RE_READING", "READ", "PARTIALLY_READ", "PAUSED", "WONT_READ", "ABANDONED", "UNSET"])
    func eachReadingStatusIsDecodedWithItsBook(value: String) async throws {
        let server = FakeGrimmory()
        server.shelve([shelving("\"\(value)\"")])

        let books = try await signedInLibrary(on: server).refresh()

        #expect(books.map { $0.readStatus?.rawValue } == [value])
    }

    /// A Book with no progress row, or one whose status was reset, has none. So does a value a
    /// newer Grimmory added: that must cost the status, not the whole Book.
    @Test func aBookWithNoReadingStatusOrAnUnknownOneHasNone() async throws {
        let server = FakeGrimmory()
        server.shelve([shelving("null"), shelving("\"SOMETHING_NEW\""), FakeGrimmory.projectHailMary])

        let books = try await signedInLibrary(on: server).refresh()

        #expect(books.map(\.readStatus) == [nil, nil, nil])
        #expect(books.map(\.shelfState) == [.untouched, .untouched, .untouched])
    }

    @Test func theReadingStatusIsKeptInTheLibraryAcrossRelaunch() async throws {
        let server = FakeGrimmory()
        server.shelve([shelving("\"READ\""), shelving("\"READING\"", of: FakeGrimmory.flatland), FakeGrimmory.projectHailMary])
        let online = try await signedInLibrary(on: server).refresh()

        let offline = try library(on: FakeGrimmory(kind: .unreachable))

        #expect(await offline.cachedBooks() == online)
        #expect(await offline.cachedBooks().map(\.shelfState) == [.finished, .inProgress, .untouched])
    }

    /// A Book cached before Dogear kept the status must still decode, or the shelf empties.
    @Test func aBookCachedBeforeReadingStatusWasKeptStillDecodes() throws {
        let book = Book(
            id: 1, title: "Book", authors: [], files: [epub], primaryFileID: nil,
            ebookCover: nil, audiobookCover: nil
        )
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(book)) as? [String: Any])
        json.removeValue(forKey: "readStatus")

        let decoded = try JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: json))

        #expect(decoded == book)
        #expect(decoded.readStatus == nil)
    }

    // MARK: Reading the Server hasn't seen yet

    /// A Positions store of its own, so each test records without meeting another's.
    private func positions(on clock: TestClock) throws -> Positions {
        let url = storeURL.deletingLastPathComponent().appending(path: "Positions-\(UUID().uuidString).store")
        return Positions(store: try PositionStore(url: url), clock: clock)
    }

    /// 2027: after every Shared position the fake Server holds.
    private func clockAfterTheServer() -> TestClock { TestClock(Date(timeIntervalSince1970: 1_800_000_000)) }

    /// The Server has seen this much and calls it Reading; reading past the end here finishes the
    /// Book on the shelf at once, as the Server would once the Outbox arrives.
    @Test func aBookFinishedHereSinceTheServerLastSawItRecedesAtOnce() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let here = try positions(on: clockAfterTheServer())

        try await here.record(.epub(EPUBLocation(href: "OEBPS/end.xhtml", throughChapter: 1, throughBook: 0.998, cfi: "epubcfi(/6/8!/4/2/1:0)")), bookFileID: 4, bookID: 4)

        #expect(book.shelfState == .inProgress)
        #expect(book.shelfState(including: await here.all()) == .finished)
    }

    /// The next save from any client undoes a hand-set status, so reading on here brings the
    /// ribbon back before the Server knows.
    @Test func aBookReadOnHereSinceTheServerMarkedItFinishedIsInProgressAgain() async throws {
        let server = FakeGrimmory()
        server.shelve([shelving("\"READ\"")])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let here = try positions(on: clockAfterTheServer())

        try await here.record(.epub(EPUBLocation(href: "OEBPS/ch03.xhtml", throughChapter: 0.2, throughBook: 0.35, cfi: "epubcfi(/6/8!/4/2/1:0)")), bookFileID: 4, bookID: 4)

        #expect(book.shelfState == .finished)
        #expect(book.shelfState(including: await here.all()) == .inProgress)
    }

    /// Grimmory starts a Book at more than 0.1 %, so at or below it nothing has changed and the
    /// Server's status stands.
    @Test(arguments: [0.0, 0.001])
    func aBookBarelyOpenedHereLeavesTheServersStatusStanding(throughBook: Double) async throws {
        let server = FakeGrimmory()
        server.shelve([shelving("\"READ\"")])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let here = try positions(on: clockAfterTheServer())

        let opened = Position.Location.epub(EPUBLocation(href: "OEBPS/ch01.xhtml", throughChapter: 0, throughBook: throughBook, cfi: "epubcfi(/6/8!/4/2/1:0)"))
        try await here.record(opened, bookFileID: 4, bookID: 4)

        #expect(book.shelfState == .finished)
        #expect(book.shelfState(including: await here.all()) == .finished)
    }

    /// The web reader's save is the later reading, so it decides for the shelf.
    @Test func whenTheServerHasReadMoreRecentlyItsStatusStands() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        // 2023: before the web reader's save in Nov 2026.
        let here = try positions(on: TestClock(Date(timeIntervalSince1970: 1_700_000_000)))

        try await here.record(.epub(EPUBLocation(href: "OEBPS/end.xhtml", throughChapter: 1, throughBook: 0.998, cfi: "epubcfi(/6/8!/4/2/1:0)")), bookFileID: 4, bookID: 4)

        #expect(book.shelfState(including: await here.all()) == .inProgress)
    }

    /// No progress row on the Server means no reading to prefer, so what's here decides.
    @Test func aBookTheServerHasNeverReadTakesItsStatusFromHere() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.mobyDick])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let here = try positions(on: clockAfterTheServer())

        try await here.record(.epub(EPUBLocation(href: "OEBPS/ch05.xhtml", throughChapter: 0.4, throughBook: 0.5, cfi: "epubcfi(/6/8!/4/2/1:0)")), bookFileID: 31, bookID: 21)

        #expect(book.shelfState == .untouched)
        #expect(book.shelfState(including: await here.all()) == .inProgress)
    }

    /// A Book's status is per Book, so the newest Position across all its files decides, not the
    /// newest in the format it was opened in.
    @Test func theMostRecentlyReadFileOfABookDecidesItsShelfState() async throws {
        var mobyDick = FakeGrimmory.mobyDick
        mobyDick.replacing = ["\"isPhysical\": false": "\"isPhysical\": false, \"readStatus\": \"READING\", \"lastReadTime\": \"2026-11-19T15:34:09Z\""]
        let server = FakeGrimmory()
        server.shelve([mobyDick])
        let book = try #require(try await signedInLibrary(on: server).refresh().first)
        let clock = clockAfterTheServer()
        let here = try positions(on: clock)

        // Listened to the end, then read partway on.
        let listenedEnd = Position.Location.audiobook(AudiobookLocation(trackIndex: 0, milliseconds: 0, throughBook: 0.998))
        try await here.record(listenedEnd, bookFileID: 32, bookID: 21)
        clock.advance(by: 60)
        try await here.record(.epub(EPUBLocation(href: "OEBPS/ch05.xhtml", throughChapter: 0.4, throughBook: 0.3, cfi: "epubcfi(/6/8!/4/2/1:0)")), bookFileID: 31, bookID: 21)

        #expect(book.shelfState(including: await here.all()) == .inProgress)

        // Back to the audiobook's end: the Book's newest Position is finished again.
        clock.advance(by: 60)
        try await here.record(Position.Location.audiobook(AudiobookLocation(trackIndex: 3, milliseconds: 1_000, throughBook: 0.999)), bookFileID: 32, bookID: 21)

        #expect(book.shelfState(including: await here.all()) == .finished)
    }
}

private extension QueuedMark {
    /// A mark made on the device, its time given by the test.
    static func read(at date: Date) -> QueuedMark { mark(.read, at: date) }
    static func unread(at date: Date) -> QueuedMark { mark(.unread, at: date) }

    private static func mark(_ status: ReadingStatus, at date: Date) -> QueuedMark {
        QueuedMark(bookID: 4, status: status, seen: .reading, madeAt: date)
    }
}
