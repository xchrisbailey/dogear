import Foundation
import SwiftData

/// The on-device copy of the library (Books and cover images), so it can be browsed offline.
public struct LibraryStore: Sendable {
    let container: ModelContainer

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        container = try ModelContainer(
            for: CachedBook.self, CachedCover.self, CachedNavigation.self, CachedContinueRows.self,
            configurations: ModelConfiguration(url: url)
        )
    }

    /// The app's store in Application Support, which iOS doesn't purge.
    public static func onDevice() throws -> LibraryStore {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return try LibraryStore(url: directory.appending(path: "Library.store"))
    }
}

@Model final class CachedBook {
    @Attribute(.unique) var id: Int
    var order: Int
    var payload: Data

    init(id: Int, order: Int, payload: Data) {
        self.id = id
        self.order = order
        self.payload = payload
    }
}

/// A single row: the libraries and shelves from the last refresh.
@Model final class CachedNavigation {
    var payload: Data

    init(payload: Data) {
        self.payload = payload
    }
}

/// A single row: the Server's continue rows from the last refresh.
@Model final class CachedContinueRows {
    var payload: Data

    init(payload: Data) {
        self.payload = payload
    }
}

@Model final class CachedCover {
    @Attribute(.unique) var key: String
    @Attribute(.externalStorage) var image: Data

    init(key: String, image: Data) {
        self.key = key
        self.image = image
    }
}

@ModelActor actor LibraryCache {
    func books() -> [Book] {
        let cached = (try? modelContext.fetch(FetchDescriptor<CachedBook>(sortBy: [SortDescriptor(\.order)]))) ?? []
        return cached.compactMap { try? JSONDecoder().decode(Book.self, from: $0.payload) }
    }

    func navigation() -> Navigation {
        let cached = (try? modelContext.fetch(FetchDescriptor<CachedNavigation>()))?.first
        return cached.flatMap { try? JSONDecoder().decode(Navigation.self, from: $0.payload) } ?? Navigation()
    }

    /// Replaces everything, so Books, libraries and shelves removed on the Server disappear here too.
    func replace(books: [Book], navigation: Navigation) throws {
        try modelContext.delete(model: CachedBook.self)
        try modelContext.delete(model: CachedNavigation.self)
        for (order, book) in books.enumerated() {
            modelContext.insert(CachedBook(id: book.id, order: order, payload: try JSONEncoder().encode(book)))
        }
        modelContext.insert(CachedNavigation(payload: try JSONEncoder().encode(navigation)))
        try modelContext.save()
    }

    func book(_ bookID: Int) -> Book? {
        var descriptor = FetchDescriptor<CachedBook>(predicate: #Predicate { $0.id == bookID })
        descriptor.fetchLimit = 1
        guard let cached = (try? modelContext.fetch(descriptor))?.first else { return nil }
        return try? JSONDecoder().decode(Book.self, from: cached.payload)
    }

    /// Writes a Book's Reading status into the cached Book, so it shows without a refresh. Leaves
    /// the Book's place in the library and every other row alone; nil when there's no such Book.
    func mark(_ status: ReadingStatus, of bookID: Int, at date: Date) -> Book? {
        var descriptor = FetchDescriptor<CachedBook>(predicate: #Predicate { $0.id == bookID })
        descriptor.fetchLimit = 1
        guard let cached = try? modelContext.fetch(descriptor).first,
              var book = try? JSONDecoder().decode(Book.self, from: cached.payload)
        else { return nil }
        book.readStatus = status
        book.markedAt = date
        guard let payload = try? JSONEncoder().encode(book) else { return nil }
        cached.payload = payload
        try? modelContext.save()
        return book
    }

    func continueRows() -> ServerContinueRows {
        let cached = (try? modelContext.fetch(FetchDescriptor<CachedContinueRows>()))?.first
        return cached.flatMap { try? JSONDecoder().decode(ServerContinueRows.self, from: $0.payload) } ?? ServerContinueRows()
    }

    func replace(_ continueRows: ServerContinueRows) throws {
        try modelContext.delete(model: CachedContinueRows.self)
        modelContext.insert(CachedContinueRows(payload: try JSONEncoder().encode(continueRows)))
        try modelContext.save()
    }

    func image(for cover: Cover) -> Data? {
        let key = Self.key(cover)
        var descriptor = FetchDescriptor<CachedCover>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return (try? modelContext.fetch(descriptor))?.first?.image
    }

    func store(_ image: Data, for cover: Cover) throws {
        modelContext.insert(CachedCover(key: Self.key(cover), image: image))
        try modelContext.save()
    }

    func clear() throws {
        try modelContext.delete(model: CachedBook.self)
        try modelContext.delete(model: CachedCover.self)
        try modelContext.delete(model: CachedNavigation.self)
        try modelContext.delete(model: CachedContinueRows.self)
        try modelContext.save()
    }

    private static func key(_ cover: Cover) -> String {
        "\(cover.bookID)/\(cover.kind.rawValue)/\(cover.updatedOn)"
    }
}
