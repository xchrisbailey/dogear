@testable import DogearCore
import Foundation
import Synchronization
import TearHost

struct OutboxAction: Codable, Sendable, Equatable {
    var op: String
    var file: Int?
    /// The Reading status a mark sets.
    var status: String?
}

struct OutboxReply: Codable, Sendable {
    var op: String
    var file: Int?
    /// The reading a record or web read made.
    var n: Int?
    /// The reading catchUp moved the reader to.
    var caughtUp: Int?
    var error: String?
    /// Whether a mark was held on the device rather than sent.
    var queued: Bool?
    /// The cached Book's Reading status after a mark, sent or held.
    var status: String?
    /// The marks a flush sent, which the cache took.
    var accepted: [AcceptedMark]?
}

struct AcceptedMark: Codable, Sendable {
    var book: Int
    var status: String
    var at: Double
}

struct Inspection: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var file: Int
        var n: Int?
        var at: Double
    }

    struct Wait: Codable, Sendable {
        var book: Int
        var status: String
        var at: Double
    }

    struct Cached: Codable, Sendable {
        var book: Int
        var status: String?
    }

    var latest: [Entry]
    var outbox: [Entry]
    /// Readings pushed over newer reading the Server already held.
    var stalePushes: [Int]
    /// Marks waiting for the Server.
    var marks: [Wait]
    /// The Reading status of each Book in the Library's cache.
    var cached: [Cached]
}

/// The real Positions actor and SharedPositions over a fake progress endpoint, one per trial.
final class PositionsApp: TearHostApp, @unchecked Sendable {
    typealias Action = OutboxAction
    typealias Reply = OutboxReply
    typealias Snap = Inspection

    let clock = TickingClock()
    let server: FakeProgressServer
    let account: Account
    let shared: SharedPositions
    let positions: Positions
    let store: PositionStore
    let library: Library
    let storeDir: URL
    private let counter = Mutex(0)
    private let recordedAt = Mutex<[Int: Date]>([:])

    init(ctx: HostCtx) throws {
        server = FakeProgressServer(clock: clock)
        let session = Session(
            server: FakeProgressServer.address, username: "reader", accessToken: "a", refreshToken: "r",
            accessTokenExpiresAt: .distantFuture, serverVersion: Session.testedServerVersion
        )
        account = Account(urlSession: server.session(), tokenStore: FixedTokenStore(session), clock: clock)
        shared = SharedPositions(account: account)
        storeDir = URL(fileURLWithPath: ctx.dataDir).appending(path: "positions-\(UUID().uuidString)")
        store = try PositionStore(url: storeDir.appending(path: "Positions.store"))
        positions = Positions(store: store, clock: clock)
        let libraryStore = try LibraryStore(url: storeDir.appending(path: "Library.store"))
        // The app's Library, with the two Books on it and no Reading status to start with.
        block {
            let cache = LibraryCache(modelContainer: libraryStore.container)
            try? await cache.replace(books: Books.all, navigation: Navigation())
        }
        library = Library(account: account, store: libraryStore, positions: positions, clock: clock)
    }

    private func next() -> Int {
        counter.withLock { $0 += 1; return $0 }
    }

    func perform(_ a: OutboxAction) async -> OutboxReply {
        var reply = OutboxReply(op: a.op, file: a.file)
        let file = a.file ?? Books.epubFile
        do {
            switch a.op {
            case "record":
                let n = next()
                let p = try await positions.record(Books.location(file: file, n: n), bookFileID: file, bookID: Books.bookID(file: file))
                recordedAt.withLock { $0[n] = p.recordedAt }
                reply.n = n
            case "flush":
                // AppModel.flushOutbox's order: the Positions first, then the marks they decide.
                try await positions.flushOutbox(to: shared)
                reply.accepted = try await library.flushMarks(to: shared).map {
                    AcceptedMark(book: $0.bookID, status: $0.status.rawValue, at: $0.madeAt.timeIntervalSince1970)
                }
            case "mark":
                let status = ReadingStatus(rawValue: a.status ?? "READ") ?? .read
                _ = try await library.mark(status, of: Books.bookID(file: file))
                let cached = await library.cachedBooks().first { $0.id == Books.bookID(file: file) }
                reply.status = cached?.readStatus?.rawValue
                reply.queued = await positions.queuedMark(bookID: Books.bookID(file: file)) != nil
            case "webMark":
                server.webMark(bookID: Books.bookID(file: file), status: a.status ?? "READ")
            case "serverDown":
                server.setDown(true)
            case "serverUp":
                server.setDown(false)
            case "catchUp":
                let format: BookFile.Format = file == Books.epubFile ? .epub : .pdf
                let p = try await positions.catchUp(format, bookID: Books.bookID(file: file), bookFileID: file, from: shared)
                reply.caughtUp = p.flatMap { Books.n(of: $0.location) }
            case "webRead":
                let n = next()
                server.webRead(bookID: Books.bookID(file: file), location: Books.location(file: file, n: n))
                reply.n = n
            case "signOut":
                // AppModel.signOut's order.
                await account.signOut()
                await library.forget()
                await positions.forget()
            default:
                throw HostError("unknown op \(a.op)")
            }
        } catch {
            reply.error = "\(error)"
        }
        return reply
    }

    func act(_ action: OutboxAction, ctx: HostCtx) throws -> OutboxReply {
        try round([action], ctx: ctx)[0]
    }

    /// Each action runs on its own task, as the app's views and scene phases start them. They
    /// start in the round's order, 1 ms apart, so the order tear drew (and replays) is the order
    /// they begin; the later one runs while the earlier one is waiting on the Server.
    func round(_ actions: [OutboxAction], ctx: HostCtx) throws -> [OutboxReply] {
        let replies = Box<[Int: OutboxReply]>([:])
        let group = DispatchGroup()
        for (i, action) in actions.enumerated() {
            if i > 0 { Thread.sleep(forTimeInterval: 0.001) }
            group.enter()
            Task.detached {
                let reply = await self.perform(action)
                replies.update { $0[i] = reply }
                group.leave()
            }
        }
        group.wait()
        let done = replies.value
        return actions.indices.map { done[$0]! }
    }

    func inspect() -> Inspection {
        block {
            let latest = await self.positions.all()
            let marks = await self.positions.queuedMarks()
            let cached = await self.library.cachedBooks()
            // A fresh context each time, so nothing it cached hides a later save.
            let outbox = await PositionCache(modelContainer: self.store.container).outbox()
            let times = self.recordedAt.withLock { $0 }
            // Stale means the Server already held newer reading done in the web reader: pushing
            // over this device's own earlier reading only carries the Server's later stamp.
            let stale = self.server.pushes.compactMap { push -> Int? in
                guard let n = push.n, let at = times[n], let held = push.heldBefore,
                      held.isWebRead, held.at > at
                else { return nil }
                return n
            }
            return Inspection(
                latest: latest.map { .init(file: $0.bookFileID, n: Books.n(of: $0.location), at: $0.recordedAt.timeIntervalSince1970) }
                    .sorted { $0.file < $1.file },
                outbox: outbox.map { .init(file: $0.position.bookFileID, n: Books.n(of: $0.position.location), at: $0.position.recordedAt.timeIntervalSince1970) }
                    .sorted { $0.file < $1.file },
                stalePushes: stale,
                marks: marks.map { .init(book: $0.bookID, status: $0.status.rawValue, at: $0.madeAt.timeIntervalSince1970) }
                    .sorted { $0.book < $1.book },
                cached: cached.map { .init(book: $0.id, status: $0.readStatus?.rawValue) }
                    .sorted { $0.book < $1.book }
            )
        }
    }

    func observe(ctx: HostCtx) -> Inspection? { inspect() }

    func close(ctx: HostCtx) throws {
        try? FileManager.default.removeItem(at: storeDir)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) { stored = value }

    var value: T { lock.withLock { stored } }
    func update(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
}

/// Runs async work from the host's synchronous hooks.
func block<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
    let result = Box<T?>(nil)
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let value = await work()
        result.update { $0 = value }
        done.signal()
    }
    done.wait()
    return result.value!
}