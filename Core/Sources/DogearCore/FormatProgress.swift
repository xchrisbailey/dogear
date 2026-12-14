import Foundation

/// One format's progress through a Book, as the catalog card shows it: the ebooks share a Read
/// line, and the audiobook has a Listened one.
public struct FormatProgress: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable, CaseIterable {
        case read
        case listened
    }

    public var kind: Kind
    /// 0…1 through the format's Book files.
    public var throughBook: Double

    public var id: Kind { kind }

    public init(kind: Kind, throughBook: Double) {
        self.kind = kind
        self.throughBook = throughBook
    }
}

extension FormatProgress.Kind {
    /// The Book files a line covers: a PDF is read like an EPUB, and MOBI, AZW3 and FB2 are read
    /// converted to one (ADR 0005).
    var formats: [BookFile.Format] {
        switch self {
        case .read: BookFile.Format.ebooks
        case .listened: [.audiobook]
        }
    }
}

extension Book {
    /// The formats the reader has started, each with how far in, newest-wins between the Positions
    /// recorded here and the Server's progress in that format (ADR 0002). A format never started
    /// has no line. The ebooks' line comes from whichever of its Book files was read most recently.
    public func formatProgress(including positions: [Position] = []) -> [FormatProgress] {
        FormatProgress.Kind.allCases.compactMap { kind in
            let fileIDs = Set(files.filter { kind.formats.contains($0.format) }.map(\.id))
            let local = positions
                .filter { fileIDs.contains($0.bookFileID) }
                .max { $0.recordedAt < $1.recordedAt }
            let server = switch kind {
            case .read: serverEbookProgress
            case .listened: serverAudiobookProgress
            }
            let throughBook: Double?
            if let local, let server {
                throughBook = server.recordedAt > local.recordedAt ? server.throughBook : local.location.throughBook
            } else {
                throughBook = local?.location.throughBook ?? server?.throughBook
            }
            // Grimmory counts a format as started only above 0.1 %, so a Book opened at its start
            // has no line.
            guard let throughBook, ShelfState(throughBook: throughBook) != nil else { return nil }
            return FormatProgress(kind: kind, throughBook: throughBook)
        }
    }
}
