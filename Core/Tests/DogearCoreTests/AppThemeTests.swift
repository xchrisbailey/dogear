import DogearCore
import Testing

/// The app theme chosen under Settings → Appearance.
struct AppThemeTests {
    @Test func savedThemeComesBack() {
        for theme in AppTheme.allCases {
            #expect(AppTheme(stored: theme.rawValue) == theme)
        }
    }

    /// Nothing saved yet, a theme this Dogear doesn't know, or a Player skin name from the
    /// version that had skins, shows Walnut & Paper.
    @Test(arguments: [nil, "", "hifi", "Walnut"] as [String?])
    func unknownThemeFallsBackToWalnut(stored: String?) {
        #expect(AppTheme(stored: stored) == .walnut)
    }

    @Test func threeThemesWithReadableNames() {
        #expect(AppTheme.allCases.map(\.name) == ["Walnut & Paper", "Oak & Daylight", "Bookcloth & Tape"])
        #expect(AppTheme.allCases.filter(\.hasDarkCanvas) == [.bookcloth])
    }

    @Test func savedLibraryAppearanceComesBack() {
        for appearance in LibraryAppearance.allCases {
            #expect(LibraryAppearance(stored: appearance.rawValue) == appearance)
        }
    }

    @Test(arguments: [nil, "", "grid", "List"] as [String?])
    func unknownLibraryAppearanceFallsBackToBookshelf(stored: String?) {
        #expect(LibraryAppearance(stored: stored) == .bookshelf)
    }

    @Test func libraryAppearancesHaveReadableNames() {
        #expect(LibraryAppearance.allCases.map(\.name) == ["Bookshelf", "Simple list"])
    }

    @Test func openableFilesRespectsKindFilter() {
        let epub = BookFile(id: 1, format: .epub, isSupported: true)
        let audio = BookFile(id: 2, format: .audiobook, isSupported: true)
        let comic = BookFile(id: 3, format: .comic, isSupported: false)
        let book = Book(id: 1, title: "Both", authors: [], files: [epub, audio, comic], primaryFileID: 1, ebookCover: nil, audiobookCover: nil)

        #expect(book.openableFiles(showing: .all) == [epub, audio])
        #expect(book.openableFiles(showing: .ebooks) == [epub])
        #expect(book.openableFiles(showing: .audiobooks) == [audio])
    }
}
