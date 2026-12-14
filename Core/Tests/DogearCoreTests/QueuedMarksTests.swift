import DogearCore
import Foundation
import Testing

/// Marks made while the Server is unreachable: held on the device, where the shelf shows them at
/// once, and sent after the Book's Positions when it's reachable again.
struct QueuedMarksTests {
    let tokenStore = InMemoryTokenStore()
    /// 2027: after every Shared position the fake Server holds, so this reading isn't Stale.
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "dogear-queued-marks-\(UUID().uuidString)")

    /// The reader's Positions over the store on disk; a second call simulates a relaunch.
    func positions(on clock: TestClock? = nil) throws -> Positions {
        Positions(store: try PositionStore(url: directory.appending(path: "Positions.store")), clock: clock ?? self.clock)
    }

    /// The Library over the store on disk, marking through the same Positions.
    func openedLibrary(on server: FakeGrimmory, positions: Positions) throws -> Library {
        Library(
            account: Account(urlSession: server.session, tokenStore: tokenStore, clock: clock),
            store: try LibraryStore(url: directory.appending(path: "Library.store")),
            positions: positions, clock: clock
        )
    }

    /// Signs in to `server`, opens the Library as after launch and refreshes it.
    func signedInLibrary(on server: FakeGrimmory, positions: Positions) async throws -> Library {
        let account = Account(urlSession: server.session, tokenStore: tokenStore, clock: clock)
        _ = try await account.signIn(address: FakeGrimmory.address, username: "reader", password: "correct horse")
        return try openedLibrary(on: server, positions: positions)
    }

    func shared(on server: FakeGrimmory) -> SharedPositions {
        SharedPositions(account: Account(urlSession: server.session, tokenStore: tokenStore, clock: clock))
    }

    func epub(_ throughBook: Double) -> Position.Location {
        .epub(EPUBLocation(
            href: "OEBPS/ch03.xhtml", throughChapter: 0.2, throughBook: throughBook, cfi: "epubcfi(/6/8!/4/2/1:0)"
        ))
    }

    func puts(_ server: FakeGrimmory, to path: String) -> [FakeGrimmory.Request] {
        server.requests.filter { $0.method == "PUT" && $0.path == path }
    }

    // MARK: Marking offline

    /// The shelf, its filter and the card follow the mark at once, from the queue, and nothing is
    /// sent while the Server is unreachable.
    @Test func anOfflineMarkShowsAtOnceAndWaitsForTheServer() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        let book = try #require(try await library.refresh().first)
        #expect(book.shelfState == .inProgress)
        server.setKind(.unreachable)

        let marked = try #require(try await library.mark(.read, of: 4))

        let queued = try #require(await here.queuedMark(bookID: 4))
        #expect(queued.status == .read)
        // What the Server holds once the Outbox arrives, which is what the flush compares against.
        #expect(queued.seen == .reading)
        #expect(queued.madeAt == clock.now())
        let shown = marked.shelfState(including: await here.all(), mark: queued)
        #expect(shown == .finished)
        #expect(LibraryFilter.finished.includes(marked, shelfState: shown))
        #expect(marked.readingStatusName(showing: queued, including: []) == "Finished")
        // The cached copy keeps the Server's status until the Server accepts the mark.
        #expect(marked.readStatus == .reading)
        #expect(marked.markedAt == nil)
    }

    /// It waits across a relaunch, and the new Library sends it.
    @Test func aQueuedMarkSurvivesARelaunch() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)

        let relaunched = try positions()
        #expect(await relaunched.queuedMarks().map(\.bookID) == [4])
        server.setKind(.grimmory)
        // The attempt made while unreachable is in the log too.
        server.clearRequests()
        let reopened = try openedLibrary(on: server, positions: relaunched)
        _ = try await reopened.flushMarks(to: shared(on: server))

        #expect(puts(server, to: "/api/v1/app/books/4/status").count == 1)
        #expect(await relaunched.queuedMarks().isEmpty)
    }

    /// A refresh rebuilds each cached Book, which starts its mark over; the queued mark is held
    /// outside the cache, so the shelf keeps following it until the Server takes it.
    @Test func aQueuedMarkSurvivesARefresh() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)
        server.setKind(.grimmory)

        let refreshed = try #require(try await library.refresh().first)

        #expect(refreshed.readStatus == .reading)
        #expect(refreshed.markedAt == nil)
        let queued = try #require(await here.queuedMark(bookID: 4))
        #expect(refreshed.shelfState(including: [], mark: queued) == .finished)
    }

    /// Signing out drops the marks with the Outbox, and nothing a flush was sending lands after.
    @Test func signingOutClearsQueuedMarks() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)
        server.setKind(.grimmory)

        let put = server.holdRequest("PUT", "/api/v1/app/books/4/status")
        let flushing = Task { try await library.flushMarks(to: shared(on: server)) }
        await put.waitUntilArrived()

        await library.forget()
        await here.forget()
        put.release()
        try await flushing.value

        #expect(await here.queuedMarks().isEmpty)
        #expect(await library.cachedBooks().isEmpty)
    }

    // MARK: Sending

    /// The Positions go first, since each one moves the Reading status a mark is compared against,
    /// then the mark; the Server's status, the cache and the queue then agree.
    @Test func marksAreSentAfterTheBooksPositions() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        let book = try #require(try await library.refresh().first)
        server.setKind(.unreachable)
        try await here.record(epub(0.4), bookFileID: 4, bookID: 4)
        let marked = try #require(try await library.mark(.unread, of: 4))
        // Reading here is what the Server will take in, so the mark replaces Reading, not nothing.
        #expect(await here.queuedMark(bookID: 4)?.seen == .reading)
        #expect(marked.shelfState(including: await here.all(), mark: await here.queuedMark(bookID: 4)) == .untouched)
        server.setKind(.grimmory)
        server.clearRequests()

        try await here.flushOutbox(to: shared(on: server))
        try await library.flushMarks(to: shared(on: server))

        #expect(server.requests.filter { $0.method == "PUT" }.map(\.path) == [
            "/api/v1/app/books/4/progress", "/api/v1/app/books/4/status",
        ])
        #expect(puts(server, to: "/api/v1/app/books/4/status").first?.json?["status"] as? String == "UNREAD")
        // The cache takes the status the Server accepted, stamped with when the reader marked it.
        let cached = try #require(try await library.cachedBooks().first)
        #expect(cached.readStatus == .unread)
        #expect(cached.markedAt == clock.now())
        #expect(await here.queuedMarks().isEmpty)
        #expect(book.shelfState(including: await here.all()) == .inProgress)
        #expect(cached.shelfState(including: await here.all()) == .untouched)
    }

    /// Another client has read or marked the Book since: the mark is dropped rather than
    /// overwriting their reading.
    @Test func aMarkTheServerHasMovedOnFromIsDropped() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.unread, of: 4)
        // The web reader finished the Book while this one was offline.
        server.setReadingStatus("READ", of: 4)
        server.setKind(.grimmory)
        server.clearRequests()

        try await library.flushMarks(to: shared(on: server))

        #expect(puts(server, to: "/api/v1/app/books/4/status").isEmpty)
        #expect(await here.queuedMarks().isEmpty)
        // The cache keeps the Server's status from the last refresh; the next one brings READ.
        #expect(try await library.cachedBooks().map(\.readStatus) == [.reading])
    }

    /// A Book that's gone, or out of the reader's reach, drops its mark without holding up the rest.
    @Test(arguments: [
        ("GET", "/api/v1/app/books/4/progress", "error-404-book", 404),
        ("PUT", "/api/v1/app/books/4/status", "error-403", 403),
    ])
    func aMarkForABookTheServerRefusesIsDropped(
        method: String, path: String, fixture: String, status: Int
    ) async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits, FakeGrimmory.flatland])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)
        _ = try await library.mark(.unread, of: 9)
        server.setKind(.grimmory)
        server.clearRequests()
        server.answer(method, path, with: FakeGrimmory.fixture(fixture, status: status))

        try await library.flushMarks(to: shared(on: server))

        #expect(puts(server, to: "/api/v1/app/books/9/status").map { $0.json?["status"] as? String } == ["UNREAD"])
        #expect(await here.queuedMarks().isEmpty)
    }

    /// A mark waits for its Book's Positions, while another Book's mark goes: every save moves the
    /// Reading status the Server works out, so the mark has to come after them.
    @Test func aMarkWaitsForItsBooksQueuedPositions() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits, FakeGrimmory.flatland])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        try await here.record(epub(0.4), bookFileID: 4, bookID: 4)
        _ = try await library.mark(.read, of: 4)
        _ = try await library.mark(.read, of: 9)
        server.setKind(.grimmory)
        server.clearRequests()

        // The marks alone, with the first Book's Position still in the Outbox.
        try await library.flushMarks(to: shared(on: server))

        #expect(puts(server, to: "/api/v1/app/books/4/status").isEmpty)
        #expect(puts(server, to: "/api/v1/app/books/9/status").count == 1)
        #expect(await here.queuedMarks().map(\.bookID) == [4])

        try await here.flushOutbox(to: shared(on: server))
        try await library.flushMarks(to: shared(on: server))

        #expect(puts(server, to: "/api/v1/app/books/4/status").count == 1)
        #expect(await here.queuedMarks().isEmpty)
    }

    /// A mark the Server refuses itself doesn't hold up the rest: the answer is about that mark, so
    /// it waits for the next flush and the later ones still go.
    @Test func aMarkTheServerRefusesWaitsWithoutHoldingUpTheRest() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits, FakeGrimmory.flatland])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)
        _ = try await library.mark(.read, of: 9)
        server.setKind(.grimmory)
        server.clearRequests()
        server.answer("PUT", "/api/v1/app/books/4/status", with: .response(status: 400, body: Data()))

        try await library.flushMarks(to: shared(on: server))

        #expect(puts(server, to: "/api/v1/app/books/9/status").count == 1)
        #expect(await here.queuedMarks().map(\.bookID) == [4])
    }

    /// An unreachable Server keeps the marks for the next flush, as it keeps the Outbox.
    @Test func anUnreachableServerKeepsTheMarks() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)

        await #expect(throws: RequestError.unreachable) { try await library.flushMarks(to: shared(on: server)) }

        #expect(await here.queuedMarks().map(\.bookID) == [4])
        server.setKind(.grimmory)
        server.clearRequests()
        try await library.flushMarks(to: shared(on: server))
        #expect(await here.queuedMarks().isEmpty)
    }

    // MARK: Later one wins

    /// Reading on after the mark is the later word: the mark is dropped and the shelf follows the
    /// Position, as the Server would once the Outbox arrives.
    @Test func aPositionRecordedAfterAQueuedMarkCancelsIt() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        let book = try #require(try await library.refresh().first)
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)
        clock.advance(by: 60)

        try await here.record(epub(0.4), bookFileID: 4, bookID: 4)

        #expect(await here.queuedMarks().isEmpty)
        #expect(book.shelfState(including: await here.all()) == .inProgress)
        server.setKind(.grimmory)
        server.clearRequests()
        try await library.flushMarks(to: shared(on: server))
        #expect(puts(server, to: "/api/v1/app/books/4/status").isEmpty)
    }

    /// A mark made after the reading is later still, so the shelf follows it.
    @Test func aMarkMadeAfterTheReadingDecidesTheShelf() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        let book = try #require(try await library.refresh().first)
        try await here.record(epub(0.4), bookFileID: 4, bookID: 4)
        #expect(book.shelfState(including: await here.all()) == .inProgress)
        server.setKind(.unreachable)
        clock.advance(by: 60)

        let marked = try #require(try await library.mark(.read, of: 4))

        let queued = try #require(await here.queuedMark(bookID: 4))
        #expect(marked.shelfState(including: await here.all(), mark: queued) == .finished)
        #expect(await here.queuedMarks().count == 1)
    }

    /// Landing where the reader already was isn't a save the Server acts on, so it cancels nothing.
    @Test func landingInABookDoesNotCancelAQueuedMark() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        _ = try await library.refresh()
        server.setKind(.unreachable)
        _ = try await library.mark(.read, of: 4)
        clock.advance(by: 60)

        try await here.recordLanding(epub(0.4), bookFileID: 4)

        #expect(await here.queuedMarks().map(\.bookID) == [4])
        let book = try #require(try await library.cachedBooks().first)
        #expect(book.shelfState(including: await here.all(), mark: await here.queuedMark(bookID: 4)) == .finished)
    }

    // MARK: Marking online

    /// A mark made online replaces one queued before it, so the later one decides and only it is sent.
    @Test func anOnlineMarkReplacesAQueuedOne() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let here = try positions()
        let library = try await signedInLibrary(on: server, positions: here)
        let book = try #require(try await library.refresh().first)
        server.setKind(.unreachable)
        _ = try await library.mark(.unread, of: 4)
        server.setKind(.grimmory)
        server.clearRequests()
        clock.advance(by: 60)

        let marked = try #require(try await library.mark(.read, of: 4))

        #expect(await here.queuedMarks().isEmpty)
        #expect(marked.shelfState(including: await here.all()) == .finished)
        #expect(puts(server, to: "/api/v1/app/books/4/status").map { $0.json?["status"] as? String } == ["READ"])
        #expect(book.shelfState == .inProgress)
    }
}
