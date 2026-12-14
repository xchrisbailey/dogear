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

    // MARK: Marking on the Server

    let tokenStore = InMemoryTokenStore()
    let storeURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-marking-\(UUID().uuidString)")
        .appending(path: "Library.store")

    /// Signs in to `server`, then opens the Library as the app would after launch.
    private func signedInLibrary(on server: FakeGrimmory, clock: any WallClock = SystemClock()) async throws -> Library {
        let account = Account(urlSession: server.session, tokenStore: tokenStore, clock: clock)
        _ = try await account.signIn(address: FakeGrimmory.address, username: "reader", password: "correct horse")
        return try library(on: server, clock: clock)
    }

    /// A Library using whatever Session is already stored, like a relaunch.
    private func library(on server: FakeGrimmory, clock: any WallClock = SystemClock()) throws -> Library {
        Library(
            account: Account(urlSession: server.session, tokenStore: tokenStore, clock: clock),
            store: try LibraryStore(url: storeURL), clock: clock
        )
    }

    /// 2027: after every Shared position the fake Server holds.
    private func clockAfterTheServer() -> TestClock { TestClock(Date(timeIntervalSince1970: 1_800_000_000)) }

    private func positions(on clock: TestClock) throws -> Positions {
        let url = storeURL.deletingLastPathComponent().appending(path: "Positions-\(UUID().uuidString).store")
        return Positions(store: try PositionStore(url: url), clock: clock)
    }

    private func statusPuts(_ server: FakeGrimmory) -> [FakeGrimmory.Request] {
        server.requests.filter { $0.method == "PUT" && $0.path.hasSuffix("/status") }
    }

    /// The status reaches the Server in the shape Grimmory takes, and the cache the shelf, filter and
    /// card read shows it at once, without a refresh.
    @Test func markingSendsTheStatusAndShowsItAtOnce() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits, FakeGrimmory.flatland])
        let library = try await signedInLibrary(on: server)
        let books = try await library.refresh()
        #expect(books.map(\.shelfState) == [.inProgress, .inProgress])

        let marked = try #require(try await library.mark(.read, of: books[0].id))

        #expect(statusPuts(server).map(\.path) == ["/api/v1/app/books/4/status"])
        #expect(statusPuts(server).first?.json?["status"] as? String == "READ")
        #expect(marked.readStatus == .read)
        #expect(marked.shelfState == .finished)
        #expect(await library.cachedBooks() == [marked, books[1]])
        #expect(await library.books(in: .everything).map(\.shelfState) == [.finished, .inProgress])
    }

    /// Unread is the other way a mark goes, and the Server keeps it for the next refresh.
    @Test func aBookMarkedUnreadIsUnreadOnTheNextRefresh() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let library = try await signedInLibrary(on: server)
        _ = try await library.refresh()

        let marked = try #require(try await library.mark(.unread, of: 4))

        #expect(statusPuts(server).first?.json?["status"] as? String == "UNREAD")
        #expect(marked.shelfState == .untouched)
        #expect(try await library.refresh().map { $0.shelfState } == [.untouched])
    }

    /// A mark keeps the reader's place: the Book reopens where they left off, and nothing is sent
    /// to the progress endpoint.
    @Test func markingLeavesTheReadersPlaceAlone() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let clock = clockAfterTheServer()
        let library = try await signedInLibrary(on: server, clock: clock)
        _ = try await library.refresh()
        let here = try positions(on: clock)
        try await here.record(.epub(EPUBLocation(href: "OEBPS/ch03.xhtml", throughChapter: 0.2, throughBook: 0.4)), bookFileID: 4, bookID: 4)
        let before = await here.all()

        let marked = try #require(try await library.mark(.unread, of: 4))

        #expect(server.requests.contains { $0.path.hasSuffix("/progress") } == false)
        #expect(await here.all() == before)
        #expect(marked.throughBook(including: before) == 0.4)
    }

    /// The mark is the later action, so reading this device did before it doesn't bring the ribbon
    /// back until the reader reads on.
    @Test func aMarkDecidesOverEarlierReadingHere() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let clock = clockAfterTheServer()
        let library = try await signedInLibrary(on: server, clock: clock)
        let book = try #require(try await library.refresh().first)
        let here = try positions(on: clock)
        try await here.record(.epub(EPUBLocation(href: "OEBPS/ch03.xhtml", throughChapter: 0.2, throughBook: 0.4)), bookFileID: 4, bookID: 4)
        #expect(book.shelfState(including: await here.all()) == .inProgress)

        let marked = try #require(try await library.mark(.read, of: 4))

        #expect(marked.shelfState(including: await here.all()) == .finished)

        // Reading on after the mark is later still, so the ribbon comes back.
        clock.advance(by: 60)
        try await here.record(.epub(EPUBLocation(href: "OEBPS/ch04.xhtml", throughChapter: 0.3, throughBook: 0.5)), bookFileID: 4, bookID: 4)
        #expect(marked.shelfState(including: await here.all()) == .inProgress)
    }

    /// Offline, the mark fails and nothing changes: the next ticket queues it instead.
    @Test func anUnreachableServerLeavesTheStatusAsItWas() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let library = try await signedInLibrary(on: server)
        let before = try await library.refresh()
        server.setKind(.unreachable)

        await #expect(throws: RequestError.unreachable) { try await library.mark(.read, of: 4) }

        #expect(await library.cachedBooks() == before)
        #expect(await library.books(in: .everything).map(\.shelfState) == [.inProgress])
    }

    /// A refused or gone Book says so, the same as elsewhere, and keeps its status.
    @Test(arguments: [
        ("PUT", "/api/v1/app/books/4/status", "error-403", 403, RequestError.forbidden),
        ("PUT", "/api/v1/app/books/4/status", "error-404-book", 404, RequestError.notFound),
    ])
    func aMarkTheServerRefusesKeepsTheStatus(method: String, path: String, fixture: String, status: Int, error: RequestError) async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let library = try await signedInLibrary(on: server)
        let before = try await library.refresh()
        server.answer(method, path, with: FakeGrimmory.fixture(fixture, status: status))

        await #expect(throws: error) { try await library.mark(.read, of: 4) }

        #expect(await library.cachedBooks() == before)
    }

    /// A Book the Library hasn't cached yet, or one a refresh has since dropped, still takes a
    /// mark on the Server; there's just no cached copy to show it in.
    @Test func markingABookTheCacheDoesNotHaveStillSendsTheStatus() async throws {
        let server = FakeGrimmory()
        server.shelve([FakeGrimmory.atomicHabits])
        let library = try await signedInLibrary(on: server)

        let marked = try await library.mark(.read, of: 4)

        #expect(statusPuts(server).map(\.path) == ["/api/v1/app/books/4/status"])
        #expect(marked == nil)
        #expect(await library.cachedBooks().isEmpty)
    }
}
