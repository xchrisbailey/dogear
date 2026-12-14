import DogearCore
import Testing

/// The Library's Reading status filter, chosen on the search field.
struct LibraryFilterTests {
    @Test func savedFilterComesBack() {
        for filter in LibraryFilter.allCases {
            #expect(LibraryFilter(stored: filter.rawValue) == filter)
        }
    }

    /// Nothing saved yet, or a filter this Dogear doesn't know, shows the whole Library.
    @Test(arguments: [nil, "", "unfinished", "Finished"] as [String?])
    func unknownFilterShowsEverything(stored: String?) {
        #expect(LibraryFilter(stored: stored) == .all)
    }

    @Test func filtersHaveReadableNames() {
        #expect(LibraryFilter.allCases.map(\.name) == ["All", "Not finished", "Unread", "In progress", "Finished"])
    }

    // MARK: The groups

    /// The spec's groups: Finished is Read alone, In progress the four values that leave a Book
    /// open, and Unread everything untouched. Abandoned and Won't read look untouched on the
    /// shelf but are only in All.
    @Test func eachStatusBelongsToItsGroups() {
        let groups: [(status: String?, filters: Set<LibraryFilter>)] = [
            (nil, [.all, .notFinished, .unread]),
            ("UNREAD", [.all, .notFinished, .unread]),
            ("UNSET", [.all, .notFinished, .unread]),
            ("ABANDONED", [.all]),
            ("WONT_READ", [.all]),
            ("READING", [.all, .notFinished, .inProgress]),
            ("RE_READING", [.all, .notFinished, .inProgress]),
            ("PAUSED", [.all, .notFinished, .inProgress]),
            ("PARTIALLY_READ", [.all, .notFinished, .inProgress]),
            ("READ", [.all, .finished]),
        ]

        for group in groups {
            let book = book(readStatus: group.status.flatMap(ReadingStatus.init(rawValue:)))
            let filters = Set(LibraryFilter.allCases.filter { $0.includes(book, shelfState: book.shelfState) })

            #expect(filters == group.filters, "\(group.status ?? "no status")")
        }
    }

    /// Reading on this device outruns the Server's status, so a Book it set aside and the reader
    /// picked up again is unfinished, as the shelf shows it.
    @Test func readingOnTheDevicePutsASetAsideBookBackAmongTheUnfinished() {
        let book = book(readStatus: .abandoned)

        #expect(LibraryFilter.notFinished.includes(book, shelfState: .inProgress))
        #expect(!LibraryFilter.unread.includes(book, shelfState: .inProgress))
        #expect(LibraryFilter.finished.includes(book, shelfState: .finished))
    }

    /// The Continue shelf is a way back into an unfinished Book, so it isn't there when the
    /// shelf only shows Books the reader has finished or not started.
    @Test func theContinueShelfStaysWhileUnfinishedBooksAreWanted() {
        #expect(LibraryFilter.allCases.filter(\.showsContinueRows) == [.all, .notFinished, .inProgress])
    }

    /// A search that found Books the filter hides says so, rather than looking like no results.
    @Test func theFilterHidesWhatASearchFound() {
        #expect(LibraryFilter.finished.hidesSearchResults(from: 2))
        #expect(LibraryFilter.unread.hidesSearchResults(from: 1))
        #expect(!LibraryFilter.finished.hidesSearchResults(from: 0))
        #expect(!LibraryFilter.all.hidesSearchResults(from: 2))
    }

    /// An empty filter names itself and the format beside it, and All keeps the Library's names.
    @Test func emptyResultsNameTheFilterAndTheFormat() {
        #expect(LibraryFilter.finished.emptyTitle(showing: .all) == "No finished Books here")
        #expect(LibraryFilter.finished.emptyTitle(showing: .ebooks) == "No finished Books here")
        #expect(LibraryFilter.finished.emptyTitle(showing: .audiobooks) == "No finished audiobooks here")
        #expect(LibraryFilter.unread.emptyTitle(showing: .all) == "No unread Books here")
        #expect(LibraryFilter.unread.emptyTitle(showing: .audiobooks) == "No unread audiobooks here")
        #expect(LibraryFilter.notFinished.emptyTitle(showing: .ebooks) == "No unfinished Books here")
        #expect(LibraryFilter.inProgress.emptyTitle(showing: .ebooks) == "No Books in progress here")
        #expect(LibraryFilter.inProgress.emptyTitle(showing: .audiobooks) == "No audiobooks in progress here")
        #expect(LibraryFilter.all.emptyTitle(showing: .all) == "Nothing here")
        #expect(LibraryFilter.all.emptyTitle(showing: .ebooks) == "No Books here")
        #expect(LibraryFilter.all.emptyTitle(showing: .audiobooks) == "No audiobooks here")
    }

    private func book(readStatus: ReadingStatus?) -> Book {
        Book(
            id: 1, title: "Book", authors: [], files: [], primaryFileID: nil,
            ebookCover: nil, audiobookCover: nil, readStatus: readStatus
        )
    }
}
