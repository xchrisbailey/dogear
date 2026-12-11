import DogearCore
import Foundation
import Synchronization
import TearHost

struct DownloadAction: Codable, Sendable, Equatable {
    var op: String
    var file: Int?
}

struct DownloadReply: Codable, Sendable {
    var op: String
    var file: Int?
    var error: String?
}

struct DownloadsSnap: Codable, Sendable {
    struct Item: Codable, Sendable {
        var file: Int
        var state: String
    }

    var downloads: [Item]
    /// Book file of each transfer the transport is running.
    var running: [Int]
}

/// The transport the app's background URLSession stands for: transfers run until the test
/// finishes, fails or the app cancels them.
final class FakeTransport: DownloadTransport {
    private let running = Mutex<[(id: String, file: Int)]>([])

    func start(_ transfer: DownloadTransfer) async {
        let path = transfer.request.url?.path ?? ""
        // books/1/download is the EPUB; audiobooks/2/track/… are the audiobook's Tracks.
        let file = path.contains("audiobooks/") ? DownloadBooks.audiobookFile : DownloadBooks.epubFile
        running.withLock { $0.append((transfer.id, file)) }
    }

    func cancel(_ transferIDs: [String]) async {
        running.withLock { $0.removeAll { transferIDs.contains($0.id) } }
    }

    func runningTransferIDs() async -> [String] {
        running.withLock { $0.map(\.id) }
    }

    var files: [Int] { running.withLock { $0.map(\.file) } }

    /// Takes the oldest running transfer off the transport, as the system does when it ends.
    func takeOldest() -> String? {
        running.withLock { $0.isEmpty ? nil : $0.removeFirst().id }
    }
}

enum DownloadBooks {
    static let epubFile = 1
    static let audiobookFile = 2
    static let epub = Book(
        id: 1, title: "E", authors: [], files: [BookFile(id: epubFile, format: .epub, isSupported: true)],
        primaryFileID: epubFile, ebookCover: nil, audiobookCover: nil
    )
    static let audiobook = Book(
        id: 2, title: "A", authors: [], files: [BookFile(id: audiobookFile, format: .audiobook, isSupported: true)],
        primaryFileID: audiobookFile, ebookCover: nil, audiobookCover: nil
    )
    /// A folder audiobook with four Tracks, from the seam 1 fixtures.
    static let info: Data = {
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try! Data(contentsOf: repo.appending(path: "Core/Tests/DogearCoreTests/Fixtures/audiobook-info-folder.json"))
    }()
}

/// The real Downloads actor over a fake Server and transport, one per trial.
final class DownloadsApp: TearHostApp, @unchecked Sendable {
    typealias Action = DownloadAction
    typealias Reply = DownloadReply
    typealias Snap = DownloadsSnap

    let transport = FakeTransport()
    let downloads: Downloads
    let directory: URL

    init(ctx: HostCtx) throws {
        let session = Session(
            server: FakeProgressServer.address, username: "reader", accessToken: "a", refreshToken: "r",
            accessTokenExpiresAt: .distantFuture, serverVersion: Session.testedServerVersion
        )
        let urlSession = fakeSession { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("users/me") { return (200, Data(#"{"canDownload":true}"#.utf8)) }
            if path.hasSuffix("audiobooks/2/info") { return (200, DownloadBooks.info) }
            return (404, Data())
        }
        let account = Account(urlSession: urlSession, tokenStore: FixedTokenStore(session))
        directory = URL(fileURLWithPath: ctx.dataDir).appending(path: "downloads-\(UUID().uuidString)")
        downloads = try Downloads(account: account, directory: directory, transport: transport)
        let downloads = downloads
        block { await downloads.checkPermission() }
    }

    func perform(_ a: DownloadAction) async -> DownloadReply {
        var reply = DownloadReply(op: a.op, file: a.file)
        let book = a.file == DownloadBooks.audiobookFile ? DownloadBooks.audiobook : DownloadBooks.epub
        do {
            switch a.op {
            case "download":
                try await downloads.download(book.files[0], of: book)
            case "remove":
                await downloads.remove(bookFileID: book.files[0].id)
            case "removeAll":
                await downloads.removeAll()
            case "finish":
                guard let id = transport.takeOldest() else { break }
                let file = directory.deletingLastPathComponent().appending(path: "transfer-\(UUID().uuidString)")
                try Data("x".utf8).write(to: file)
                await downloads.transferFinished(id, status: 200, file: file)
            case "lose":
                guard let id = transport.takeOldest() else { break }
                await downloads.transferFailed(id)
            default:
                throw HostError("unknown op \(a.op)")
            }
        } catch {
            reply.error = "\(error)"
        }
        return reply
    }

    func act(_ action: DownloadAction, ctx: HostCtx) throws -> DownloadReply {
        try round([action], ctx: ctx)[0]
    }

    /// As PositionsApp.round: own tasks, started in the round's order 1 ms apart.
    func round(_ actions: [DownloadAction], ctx: HostCtx) throws -> [DownloadReply] {
        let replies = Box<[Int: DownloadReply]>([:])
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

    /// A failed transfer cancels its siblings from a task of its own.
    func settle(ctx: HostCtx) throws {
        Thread.sleep(forTimeInterval: 0.02)
    }

    func inspect() -> DownloadsSnap {
        let downloads = downloads
        let list = block { await downloads.list }
        return DownloadsSnap(
            downloads: list.downloads.map { d in
                let state = switch d.state {
                case .downloading: "downloading"
                case .finished: "finished"
                case .failed: "failed"
                }
                return .init(file: d.bookFileID, state: state)
            },
            running: transport.files
        )
    }

    func observe(ctx: HostCtx) -> DownloadsSnap? { inspect() }

    func close(ctx: HostCtx) throws {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Downloads started, finished, lost, removed and cleared on sign-out, two at a time.
struct DownloadsTest: TearTest {
    typealias State = Void
    typealias Action = DownloadAction

    func info() -> TestInfo {
        TestInfo(id: "downloads", description: "Downloads and their transfers", maxSteps: 8, hosts: ["downloads"], concurrency: 3)
    }

    func hosts() -> [String: AnyTearHost] {
        ["downloads": AnyTearHost(DownloadsApp.self)]
    }

    func choices(_ w: World<Void>) -> [Choice<DownloadAction>] {
        [
            .generated(name: "download", gen: g.object(["op": "download", "file": g.int(1, 2)]), weight: 4),
            .generated(name: "remove", gen: g.object(["op": "remove", "file": g.int(1, 2)]), weight: 2),
            .exact(DownloadAction(op: "removeAll"), weight: 1),
            .exact(DownloadAction(op: "finish"), weight: 3),
            .exact(DownloadAction(op: "lose"), weight: 1),
        ]
    }

    func act(_ w: inout World<Void>, _ action: DownloadAction) throws {
        _ = w.send("downloads", action)
    }

    func check(_ w: World<Void>) throws {
        let seen = w.app("downloads", DownloadsApp.self).inspect()
        let files = seen.downloads.map(\.file)
        if Set(files).count != files.count {
            throw TestFailure.knownBug("download-twice-during-info-fetch", issue: "#53")
        }
        try assert(Set(files).count == files.count, "one-download-per-file", "Downloads list \(files)")
        // Nothing transfers in the background that the reader can't see or remove.
        for file in Set(seen.running) {
            let state = seen.downloads.first { $0.file == file }?.state
            if state == nil {
                throw TestFailure.knownBug("transfer-started-after-remove", issue: "#54")
            }
            if state == "failed" {
                throw TestFailure.knownBug("previous-attempt-hits-retry", issue: "#55")
            }
            try assert(state == "downloading", "no-orphan-transfer", "\(seen.running.filter { $0 == file }.count) transfer(s) running for Book file \(file), whose Download is \(state ?? "gone")")
        }
    }
}