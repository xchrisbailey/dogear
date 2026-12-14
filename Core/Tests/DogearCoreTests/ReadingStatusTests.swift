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

    @Test func aBookWithNoReadingStatusIsUntouched() {
        let read = Book(
            id: 1, title: "Book", authors: [], files: [epub], primaryFileID: nil,
            ebookCover: nil, audiobookCover: nil, readStatus: .read
        )

        #expect(book(files: [epub]).shelfState == .untouched)
        #expect(read.shelfState == .finished)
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

    // MARK: The Server's status

    let tokenStore = InMemoryTokenStore()
    let storeURL = FileManager.default.temporaryDirectory
        .appending(path: "dogear-reading-status-\(UUID().uuidString)")
        .appending(path: "Library.store")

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
}
