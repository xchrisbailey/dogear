import DogearCore
import Foundation

/// Two Books: an EPUB (Book 1, Book file 1) and a PDF (Book 2, Book file 2). Every spot read is
/// a fresh number `n`, written into the EPUB's CFI or as the PDF's page, so a push or a Shared
/// position names the reading it came from.
enum Books {
    static let epubFile = 1
    static let pdfFile = 2

    static func bookID(file: Int) -> Int { file }

    /// The two Books as the Library caches them, with no Reading status to start with.
    static let all = [epubFile, pdfFile].map { file in
        Book(
            id: bookID(file: file), title: "Book \(file)", authors: [],
            files: [BookFile(id: file, format: file == epubFile ? .epub : .pdf, isSupported: true)],
            primaryFileID: file, ebookCover: nil, audiobookCover: nil
        )
    }

    static func location(file: Int, n: Int) -> Position.Location {
        if file == epubFile {
            return .epub(EPUBLocation(
                href: "ch\(n % 7).xhtml", throughChapter: 0.5, throughBook: Double(n % 10) / 10,
                cfi: "epubcfi(/6/2!/4/2:\(n))"
            ))
        }
        return .pdf(PDFLocation(page: n, throughBook: Double(n % 10) / 10))
    }

    /// The reading a pushed `positionData` names.
    static func n(positionData: String?) -> Int? {
        guard let data = positionData else { return nil }
        if let colon = data.lastIndex(of: ":") {
            return Int(data[data.index(after: colon)...].dropLast())
        }
        return Int(data)
    }

    static func n(of location: Position.Location) -> Int? {
        switch location {
        case let .epub(l): n(positionData: l.cfi)
        case let .pdf(l): l.page
        case .audiobook: nil
        }
    }
}