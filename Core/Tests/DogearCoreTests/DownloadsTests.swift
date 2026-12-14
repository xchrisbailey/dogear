import DogearCore
import Foundation
import Testing

/// Downloads: Book files kept on the device, only for readers the Server lets download.
struct DownloadsTests {
    let server = FakeGrimmory()
    /// With its audiobook's info, borrowed from another Book's.
    static let mobyDick = FakeGrimmory.ShelvedBook(
        detail: "book-detail-multi-file", audiobookInfo: "audiobook-info-single", replacing: ["\"bookFileId\": 5": "\"bookFileId\": 32"]
    )

    func signedIn() async throws -> Account {
        server.shelve([FakeGrimmory.atomicHabits, FakeGrimmory.slaughterhouseFive, Self.mobyDick])
        let account = Account(urlSession: server.session, tokenStore: InMemoryTokenStore())
        _ = try await account.signIn(address: FakeGrimmory.address, username: "reader", password: "correct horse")
        return account
    }

    static func directory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "dogear-downloads-\(UUID().uuidString)")
    }

    func downloads(_ account: Account, in directory: URL = directory()) async throws -> (Downloads, FakeTransport) {
        let transport = FakeTransport(server: server)
        let downloads = try Downloads(account: account, directory: directory, transport: transport)
        transport.attach(downloads)
        return (downloads, transport)
    }

    func book(_ id: Int, _ account: Account) async throws -> Book {
        let store = try LibraryStore(url: Self.directory().appending(path: "Library.store"))
        let positions = Positions(store: try PositionStore(url: Self.directory().appending(path: "Positions.store")))
        return try #require(try await Library(account: account, store: store, positions: positions).refresh().first { $0.id == id })
    }

    @Test(arguments: [
        (canDownload: false, isAdmin: false, allowed: false),
        (canDownload: true, isAdmin: false, allowed: true),
        // Grimmory lets admins download whatever their permissions say.
        (canDownload: false, isAdmin: true, allowed: true),
    ])
    func downloadingFollowsTheReadersPermission(canDownload: Bool, isAdmin: Bool, allowed: Bool) async throws {
        server.setPermissions(canDownload: canDownload, isAdmin: isAdmin)
        let account = try await signedIn()
        let (downloads, _) = try await downloads(account)
        let mobyDick = try await book(21, account)
        // The audiobook isn't the primary file, and Grimmory doesn't check the permission for those.
        let audiobook = try #require(mobyDick.files.first { $0.format == .audiobook })

        await downloads.checkPermission()

        #expect(await downloads.list.canDownload == allowed)
        if allowed {
            try await downloads.download(audiobook, of: mobyDick)
            #expect(await downloads.list.download(bookFileID: audiobook.id)?.state == .finished)
        } else {
            await #expect(throws: DownloadError.notAllowed) { try await downloads.download(audiobook, of: mobyDick) }
            #expect(!server.requests.contains { $0.path.hasSuffix("/download") })
            #expect(await downloads.list.downloads.isEmpty)
        }
    }

    @Test func downloadedEPUBOpensFromTheDevice() async throws {
        let account = try await signedIn()
        let (downloads, transport) = try await downloads(account)
        await downloads.checkPermission()
        let atomicHabits = try await book(4, account)
        let epub = try #require(atomicHabits.files.first)
        transport.hold()

        try await downloads.download(epub, of: atomicHabits)

        // Until it has arrived, the EPUB opens from the Server.
        #expect(await downloads.list.download(bookFileID: 4)?.state == .downloading(progress: 0))
        #expect(await downloads.downloaded(epub) == nil)
        // Queued transfers can outlive the access token.
        server.expireAccessTokens()
        await transport.release()

        guard case let .epub(file)? = await downloads.downloaded(epub) else {
            Issue.record("not downloaded")
            return
        }
        #expect(try Data(contentsOf: file) == FakeGrimmory.fileBytes(bookID: 4, fileID: 4))
        #expect(file.pathExtension == "epub")
        #expect(transport.started.map(\.request.url?.path) == ["/api/v1/books/4/download", "/api/v1/books/4/download"])
        #expect(transport.started.last?.request.value(forHTTPHeaderField: "Authorization") == "Bearer access-2")
    }

    @Test func downloadedMOBIIsKeptAsSentForTheReaderToConvert() async throws {
        let account = try await signedIn()
        let (downloads, _) = try await downloads(account)
        await downloads.checkPermission()
        let mobyDick = try await book(21, account)
        let mobi = try #require(mobyDick.files.first { $0.format == .mobi })

        try await downloads.download(mobi, of: mobyDick)

        guard case let .convertible(file)? = await downloads.downloaded(mobi) else {
            Issue.record("not downloaded")
            return
        }
        #expect(try Data(contentsOf: file) == FakeGrimmory.fileBytes(bookID: 21, fileID: mobi.id))
        #expect(file.pathExtension == "mobi")
    }

    @Test func downloadedFolderAudiobookPlaysTrackByTrackOfflineAfterARelaunch() async throws {
        let account = try await signedIn()
        let directory = Self.directory()
        let (downloads, _) = try await downloads(account, in: directory)
        await downloads.checkPermission()
        let slaughterhouseFive = try await book(6, account)
        let audiobook = try #require(slaughterhouseFive.files.first)
        try await downloads.download(audiobook, of: slaughterhouseFive)

        server.setKind(.unreachable)
        let (relaunched, _) = try await self.downloads(account, in: directory)

        #expect(await relaunched.list.canDownload)
        guard case let .audiobook(downloaded)? = await relaunched.downloaded(audiobook) else {
            Issue.record("not downloaded")
            return
        }
        let info = try await downloaded.info()
        #expect(info.bookFileID == 6)
        #expect(info.tracks.map(\.index) == [0, 1, 2, 80])
        let stream = try #require(await downloaded.streamUpdates().first { _ in true })
        #expect(stream.track(80).isFileURL)
        #expect(stream.track(80).pathExtension == "mp3")
        #expect(try Data(contentsOf: stream.track(80)) == Data("audio-6-track-80".utf8))
    }

    @Test func storageIsCountedPerBookAndRemovedOnlyByTheReader() async throws {
        let account = try await signedIn()
        let (downloads, transport) = try await downloads(account)
        await downloads.checkPermission()
        let mobyDick = try await book(21, account)
        let epub = try #require(mobyDick.files.first { $0.format == .epub })
        let audiobook = try #require(mobyDick.files.first { $0.format == .audiobook })
        let atomicHabits = try await book(4, account)
        try await downloads.download(epub, of: mobyDick)
        try await downloads.download(audiobook, of: mobyDick)
        transport.hold()
        try await downloads.download(try #require(atomicHabits.files.first), of: atomicHabits)

        let list = await downloads.list
        // "file-21-31" and "file-21-32".
        #expect(list.bytes(ofBook: 21) == 20)
        #expect(list.bytes(ofBook: 4) == 0)
        #expect(list.totalBytes == 20)
        // A Book that leaves the library keeps its Downloads until the reader removes them.
        server.shelve([])
        let store = try LibraryStore(url: Self.directory().appending(path: "Library.store"))
        let positions = Positions(store: try PositionStore(url: Self.directory().appending(path: "Positions.store")))
        _ = try await Library(account: account, store: store, positions: positions).refresh()
        #expect(await downloads.list.downloads.count == 3)

        await downloads.remove(bookFileID: 31)
        #expect(await downloads.downloaded(epub) == nil)
        #expect(await downloads.list.totalBytes == 10)

        await downloads.removeAllFinished()
        #expect(await downloads.list.downloads.map(\.bookFileID) == [4])
        #expect(await downloads.downloaded(audiobook) == nil)
    }

    @Test func aFailedDownloadSaysWhyAndRetriesFromTheBookFileAlone() async throws {
        let account = try await signedIn()
        let (downloads, transport) = try await downloads(account)
        await downloads.checkPermission()
        let atomicHabits = try await book(4, account)
        let epub = try #require(atomicHabits.files.first)
        transport.hold()
        try await downloads.download(epub, of: atomicHabits)

        server.setKind(.unreachable)
        await transport.release()

        let failed = try #require(await downloads.list.download(bookFileID: 4))
        #expect(failed.state == .failed)
        #expect(failed.failure == .unreachable)
        #expect(failed.failure?.canRetry == true)

        // From the Downloads list, which has no Book to hand.
        server.setKind(.grimmory)
        try await downloads.retry(bookFileID: 4)

        let retried = try #require(await downloads.list.download(bookFileID: 4))
        #expect(retried.state == .finished)
        #expect(retried.failure == nil)
    }

    @Test func aBookFileGoneFromTheServerIsNotWorthRetrying() async throws {
        let account = try await signedIn()
        let (downloads, transport) = try await downloads(account)
        await downloads.checkPermission()
        let atomicHabits = try await book(4, account)
        transport.hold()
        try await downloads.download(try #require(atomicHabits.files.first), of: atomicHabits)

        server.shelve([])
        await transport.release()

        let failed = try #require(await downloads.list.download(bookFileID: 4))
        #expect(failed.failure == .gone)
        #expect(failed.failure?.canRetry == false)
    }

    @Test func aSecondTapDuringTheAudiobookInfoFetchAddsOneDownload() async throws {
        let account = try await signedIn()
        let (downloads, transport) = try await downloads(account)
        await downloads.checkPermission()
        let slaughterhouseFive = try await book(6, account)
        let audiobook = try #require(slaughterhouseFive.files.first)
        transport.hold()

        // Both taps pass the "already downloading" check before either has an entry to find.
        async let first: Void = downloads.download(audiobook, of: slaughterhouseFive)
        async let second: Void = downloads.download(audiobook, of: slaughterhouseFive)
        _ = try await (first, second)

        #expect(await downloads.list.downloads.map(\.bookFileID) == [audiobook.id])
        // One folder audiobook's worth of Track transfers, not two.
        #expect(transport.started.count == 4)
    }

    @Test func removingADownloadWhileItsTransfersStartLeavesNoOrphanTransfers() async throws {
        let account = try await signedIn()
        let transport = PausedTransport()
        let downloads = try Downloads(account: account, directory: Self.directory(), transport: transport)
        await downloads.checkPermission()
        let slaughterhouseFive = try await book(6, account)
        let audiobook = try #require(slaughterhouseFive.files.first)

        let starting = Task { try await downloads.download(audiobook, of: slaughterhouseFive) }
        let first = try #require(await transport.starts.first { _ in true })
        // The first Track is still starting when the reader removes the Download.
        await downloads.removeAll()
        try await starting.value

        #expect(transport.started == [first.id])
        #expect(transport.running.isEmpty)
        #expect(await downloads.list.downloads.isEmpty)
    }

    @Test func aRetryDoesNotTakeTheLastAttemptsLateFailure() async throws {
        let account = try await signedIn()
        let (downloads, transport) = try await downloads(account)
        await downloads.checkPermission()
        let slaughterhouseFive = try await book(6, account)
        let audiobook = try #require(slaughterhouseFive.files.first)
        transport.hold()
        try await downloads.download(audiobook, of: slaughterhouseFive)
        let lastAttempt = transport.started.map(\.id)
        #expect(lastAttempt.count == 4)

        server.setKind(.unreachable)
        await transport.release()
        #expect(await downloads.list.download(bookFileID: audiobook.id)?.state == .failed)

        server.setKind(.grimmory)
        transport.hold()
        try await downloads.retry(bookFileID: audiobook.id)
        let retried = transport.started.map(\.id).filter { !lastAttempt.contains($0) }
        #expect(retried.count == 4)
        #expect(Set(await transport.runningTransferIDs()) == Set(retried))

        // The last attempt's transfer reports back after the retry has begun.
        await downloads.transferFailed(try #require(lastAttempt.dropFirst().first))

        #expect(await downloads.list.download(bookFileID: audiobook.id)?.state == .downloading(progress: 0))
        #expect(Set(await transport.runningTransferIDs()) == Set(retried))
    }
}
