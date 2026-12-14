import Foundation

/// Reads and writes the Server's side of reading through its app endpoints: the Shared position
/// Grimmory's web reader and Dogear both pick up from, and the Book's Reading status.
public struct SharedPositions: Sendable {
    private let account: Account

    public init(account: Account) {
        self.account = account
    }

    /// Sends `position` as the Book file's Shared position. The Server stamps it with its own time.
    public func push(_ position: Position, bookID: Int) async throws(RequestError) {
        let body: FileProgressUpdate
        switch position.location {
        case let .epub(location):
            body = FileProgressUpdate(fileProgress: .init(
                bookFileId: position.bookFileID,
                positionData: location.cfi,
                positionHref: location.href,
                progressPercent: percent(location.throughBook),
                contentSourceProgressPercent: percent(location.throughChapter)
            ))
        case let .pdf(location):
            // The Server parses `positionData` as an integer for PDFs.
            body = FileProgressUpdate(fileProgress: .init(
                bookFileId: position.bookFileID,
                positionData: String(location.page),
                progressPercent: percent(location.throughBook)
            ))
        case let .audiobook(location):
            body = FileProgressUpdate(fileProgress: .init(
                bookFileId: position.bookFileID,
                positionData: String(location.milliseconds),
                positionHref: String(location.trackIndex),
                // Rounded to 0.1 like the web player's saves.
                progressPercent: (percent(location.throughBook) * 10).rounded() / 10
            ))
        }
        var request = try await request(bookID: bookID)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        try await account.deliver(request)
    }

    /// Sets the Book's Reading status. The call carries no client time, so the Server stamps it with
    /// its own; marks can't be ordered newest-wins the way Positions are (ADR 0002).
    public func mark(_ status: ReadingStatus, of bookID: Int) async throws(RequestError) {
        guard let server = await account.session?.server else { throw .signedOut }
        var request = URLRequest(url: server.appending(path: "api/v1/app/books/\(bookID)/status"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // An empty body would have the Server refuse the mark for a reason that isn't the reader's.
        guard let body = try? JSONEncoder().encode(["status": status.rawValue]) else { throw .serverChanged }
        request.httpBody = body
        try await account.deliver(request)
    }

    /// 0…100. JSON has no NaN or infinity, so one would leave the body empty and the Server would
    /// refuse the push, holding up the Outbox behind it.
    private func percent(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) * 100 : 0
    }

    /// The Book file's Shared position in `format`, or nil if it was never read anywhere.
    public func latest(_ format: BookFile.Format, bookID: Int, bookFileID: Int) async throws(RequestError) -> Position? {
        try await progress(bookID: bookID).position(format, bookFileID: bookFileID)
    }

    /// Everything the Server holds for the Book, so one fetch serves each of its Book files.
    func progress(bookID: Int) async throws(RequestError) -> Progress {
        try await account.fetch(Progress.self, try await request(bookID: bookID))
    }

    private func request(bookID: Int) async throws(RequestError) -> URLRequest {
        guard let server = await account.session?.server else { throw .signedOut }
        return URLRequest(url: server.appending(path: "api/v1/app/books/\(bookID)/progress"))
    }

    // Grimmory sends Instants, with fractional seconds only when they're non-zero.
    static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }

    /// Only `fileProgress`: the deprecated per-type fields would be saved over it.
    private struct FileProgressUpdate: Encodable {
        struct FileProgress: Encodable {
            var bookFileId: Int
            var positionData: String?
            var positionHref: String?
            var progressPercent: Double
            var contentSourceProgressPercent: Double?
        }

        var fileProgress: FileProgress
    }

    /// The Server answers reads with its older per-format objects, each stamped `updatedAt`,
    /// not the `fileProgress` shape it's written with.
    struct Progress: Decodable {
        struct EPUB: Decodable {
            var cfi: String?
            var href: String?
            var percentage: Double?
            var updatedAt: String?

            var progress: ServerProgress? { serverProgress(percentage, updatedAt) }
        }

        struct PDF: Decodable {
            var page: Int?
            var percentage: Double?
            var updatedAt: String?

            var progress: ServerProgress? { serverProgress(percentage, updatedAt) }
        }

        struct Audiobook: Decodable {
            var positionMs: Int?
            var trackIndex: Int?
            var percentage: Double?
            var updatedAt: String?

            var progress: ServerProgress? { serverProgress(percentage, updatedAt) }
        }

        var epubProgress: EPUB?
        var pdfProgress: PDF?
        var audiobookProgress: Audiobook?
        /// The Server's Reading status; absent when it holds none. A value a newer Grimmory adds
        /// reads as none, so it can't fail the decode.
        var readStatus: String?

        /// The Reading status a queued mark is compared against at the flush.
        var status: ReadingStatus? { readStatus.flatMap(ReadingStatus.init(rawValue:)) }

        /// How far in each of the Book's formats, and when, as the catalog card's lines show them.
        /// Grimmory keeps the EPUB and PDF objects apart, so the newer of those two is the Book's
        /// ebook progress.
        func latestFormatProgress() -> (ebook: ServerProgress?, audiobook: ServerProgress?) {
            ([epubProgress?.progress, pdfProgress?.progress].compactMap(\.self).max { $0.recordedAt < $1.recordedAt },
             audiobookProgress?.progress)
        }

        /// Compared by the format's own `updatedAt` rather than the Book's `lastReadTime`, which
        /// also moves when another of the Book's files is read.
        func position(_ format: BookFile.Format, bookFileID: Int) -> Position? {
            switch format {
            case .epub, .mobi, .azw3, .fb2:
                // Grimmory keeps MOBI, AZW3 and FB2 Positions as EPUB ones, and so does Dogear.
                // The Server keeps it per Book and drops the spot in the Chapter, so `throughChapter` is 0.
                guard let epub = epubProgress, let href = epub.href,
                      let recordedAt = epub.updatedAt.flatMap(SharedPositions.date)
                else { return nil }
                let location = EPUBLocation(
                    href: String(href.prefix { $0 != "#" }),
                    throughChapter: 0,
                    throughBook: (epub.percentage ?? 0) / 100,
                    cfi: epub.cfi
                )
                return Position(bookFileID: bookFileID, location: .epub(location), recordedAt: recordedAt)
            case .pdf:
                guard let pdf = pdfProgress, let page = pdf.page,
                      let recordedAt = pdf.updatedAt.flatMap(SharedPositions.date)
                else { return nil }
                let location = PDFLocation(page: page, throughBook: (pdf.percentage ?? 0) / 100)
                return Position(bookFileID: bookFileID, location: .pdf(location), recordedAt: recordedAt)
            case .audiobook:
                guard let audiobook = audiobookProgress, let milliseconds = audiobook.positionMs,
                      let recordedAt = audiobook.updatedAt.flatMap(SharedPositions.date)
                else { return nil }
                let location = AudiobookLocation(
                    // The web player only saves a Track for folder audiobooks.
                    trackIndex: audiobook.trackIndex ?? 0,
                    milliseconds: milliseconds,
                    throughBook: (audiobook.percentage ?? 0) / 100
                )
                return Position(bookFileID: bookFileID, location: .audiobook(location), recordedAt: recordedAt)
            case .comic, .other:
                // Dogear can't open these, so it never reads or records Positions in them.
                return nil
            }
        }
    }
}

/// A per-format progress object's percentage and time, ready for the catalog card. nil until the
/// Server has both.
private func serverProgress(_ percentage: Double?, _ updatedAt: String?) -> ServerProgress? {
    guard let percentage, let recordedAt = updatedAt.flatMap(SharedPositions.date) else { return nil }
    return ServerProgress(throughBook: percentage / 100, recordedAt: recordedAt)
}
