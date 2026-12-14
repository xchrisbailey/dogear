import DogearCore
import SwiftUI

// PROTOTYPE for #63, "How do finished Books look on spines, cassettes and list rows?". Throwaway:
// lives only on the prototype/reading-status-look branch and is never merged.
//
// Three variants of untouched / in progress / finished, switchable from the bar at the foot
// (arrows cycle variants, the theme button cycles themes).
// Launch with: -ReadingStatusPrototype YES [-prototypeVariant A|B|C] [-prototypeTheme walnut|oak|bookcloth]
//              [-prototypeSection all|shelves|list]

enum ProtoStatus: Equatable {
    case untouched
    case inProgress(Double)
    case finished

    var isFinished: Bool { self == .finished }
    var through: Double? { if case let .inProgress(value) = self { value } else { nil } }
}

struct ProtoBook: Identifiable {
    let book: Book
    let status: ProtoStatus
    var id: Int { book.id }
}

private enum Samples {
    static func ebook(_ id: Int, _ title: String, _ author: String, _ status: ProtoStatus) -> ProtoBook {
        ProtoBook(book: Book(
            id: id, title: title, authors: [author],
            files: [BookFile(id: id * 10, format: .epub, isSupported: true, sizeKB: 400 + id * 37)],
            primaryFileID: id * 10, ebookCover: nil, audiobookCover: nil
        ), status: status)
    }

    static func audiobook(_ id: Int, _ title: String, _ author: String, _ status: ProtoStatus) -> ProtoBook {
        ProtoBook(book: Book(
            id: id, title: title, authors: [author],
            files: [BookFile(id: id * 10, format: .audiobook, isSupported: true)],
            primaryFileID: id * 10, ebookCover: nil, audiobookCover: nil
        ), status: status)
    }

    static let shelf = [
        ebook(1, "The Quiet Harbour", "Ellis Marrow", .finished),
        ebook(2, "Salt and Iron", "Ada Penhallow", .inProgress(0.34)),
        ebook(3, "North of Nowhere", "Tom Ashby", .untouched),
        ebook(4, "A Field Guide to Fog", "Rhea Lindqvist", .finished),
        ebook(5, "Lantern Year", "J. Okafor", .inProgress(0.91)),
        ebook(6, "Common Birds", "Mae Holloway", .untouched),
    ]

    static let cassettes = [
        audiobook(11, "The Long Way Down", "Iris Vane", .inProgress(0.45)),
        audiobook(12, "Small Engines", "Bo Carver", .finished),
        audiobook(13, "Weather Stations", "Lena Park", .untouched),
    ]

    static let rows = [
        ebook(21, "Salt and Iron", "Ada Penhallow", .inProgress(0.34)),
        ebook(22, "The Quiet Harbour", "Ellis Marrow", .finished),
        audiobook(23, "Small Engines", "Bo Carver", .finished),
        ebook(24, "North of Nowhere", "Tom Ashby", .untouched),
    ]
}

struct ReadingStatusPrototype: View {
    let library: Library

    private static let variants = ["A", "B", "C"]
    private static let names = ["A": "Gilt seal & stamp", "B": "Finished recede", "C": "Bookend"]

    @State private var variant = UserDefaults.standard.string(forKey: "prototypeVariant") ?? "A"
    @State private var theme = AppTheme(stored: UserDefaults.standard.string(forKey: "prototypeTheme"))
    @State private var coverColors = CoverColors()
    private let section = UserDefaults.standard.string(forKey: "prototypeSection") ?? "all"

    var body: some View {
        ProtoContent(variant: variant, section: section, library: library)
            .environment(coverColors)
            .safeAreaInset(edge: .bottom) { switcher }
            .appTheme(theme)
    }

    private var switcher: some View {
        HStack(spacing: 14) {
            Button { cycle(-1) } label: { Image(systemName: "chevron.left") }
            Text("\(variant) · \(Self.names[variant] ?? "")").monospacedDigit()
            Button { cycle(1) } label: { Image(systemName: "chevron.right") }
            Divider().frame(height: 18).overlay(.white.opacity(0.4))
            Button(theme.name) {
                let all = AppTheme.allCases
                theme = all[(all.firstIndex(of: theme)! + 1) % all.count]
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.black.opacity(0.85), in: .capsule)
        .shadow(radius: 6)
        .padding(.bottom, 4)
    }

    private func cycle(_ step: Int) {
        let index = Self.variants.firstIndex(of: variant) ?? 0
        variant = Self.variants[(index + step + Self.variants.count) % Self.variants.count]
    }
}

private struct ProtoContent: View {
    let variant: String
    let section: String
    let library: Library

    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if section != "list" {
                    heading("Spines")
                    shelf(ordered(Samples.shelf)) { item in spine(item) }
                    heading("Cassettes")
                    shelf(ordered(Samples.cassettes)) { item in cassette(item) }
                }
                if section != "shelves" {
                    heading("Simple list")
                    list
                }
            }
            .padding(.vertical, 12)
        }
        .background(palette.canvas.ignoresSafeArea())
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.headline).foregroundStyle(palette.text).padding(.horizontal, 16)
    }

    /// Variant C moves finished Books to the end of the shelf, behind a bookend.
    private func ordered(_ items: [ProtoBook]) -> [ProtoBook] {
        variant == "C" ? items.filter { !$0.status.isFinished } + items.filter(\.status.isFinished) : items
    }

    private func shelf(_ items: [ProtoBook], @ViewBuilder item: @escaping (ProtoBook) -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, book in
                    if variant == "C", book.status.isFinished, index == 0 || !items[index - 1].status.isFinished {
                        Bookend()
                    }
                    item(book)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .background { ShelfBacking() }
            ShelfLedge()
        }
    }

    // MARK: Spines

    @ViewBuilder private func spine(_ item: ProtoBook) -> some View {
        let base = BookSpine(book: item.book, spine: sized(item.book), throughBook: item.status.through, download: .none, library: library)
        switch (variant, item.status.isFinished) {
        case ("A", true):
            base.overlay(alignment: .top) { GiltSeal().offset(y: -9) }
        case ("B", true):
            base.saturation(0.15).brightness(-0.18).scaleEffect(0.93, anchor: .bottom).opacity(0.85)
        default:
            base
        }
    }

    private func sized(_ book: Book) -> Spine {
        var spine = Spine(book: book)
        spine.thickness = variant == "C" ? 50 : 54
        return spine
    }

    // MARK: Cassettes

    @ViewBuilder private func cassette(_ item: ProtoBook) -> some View {
        let base = CassetteCase(book: item.book, throughBook: item.status.through, download: .none)
            .frame(width: variant == "C" ? 96 : 108)
        switch (variant, item.status.isFinished) {
        case ("A", true):
            base.overlay(alignment: .bottom) { RubberStamp(text: "PLAYED").padding(.bottom, 10) }
        case ("B", true):
            base.saturation(0.15).brightness(-0.18).scaleEffect(0.93, anchor: .bottom).opacity(0.85)
        default:
            base
        }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        let rows = Samples.rows
        VStack(alignment: .leading, spacing: 10) {
            if variant == "C" {
                ForEach(rows.filter { !$0.status.isFinished }) { ProtoRow(item: $0, variant: variant, library: library) }
                HStack(spacing: 8) {
                    Text("FINISHED").font(.caption.weight(.bold)).tracking(1.5)
                    Rectangle().frame(height: 1)
                }
                .foregroundStyle(palette.textSecondary)
                .padding(.top, 6)
                ForEach(rows.filter(\.status.isFinished)) { ProtoRow(item: $0, variant: variant, library: library) }
            } else {
                ForEach(rows) { ProtoRow(item: $0, variant: variant, library: library) }
            }
        }
        .padding(.horizontal, 16)
    }
}

/// A round gilt seal with a check, hanging where the ribbon would: ribbon = reading, seal = finished.
private struct GiltSeal: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 9, weight: .black))
            .foregroundStyle(Color(SpineColor.ink))
            .frame(width: 20, height: 20)
            .background(
                Circle().fill(RadialGradient(
                    colors: [Color(hex: 0xF7E3A1), Color(SpineColor.foil), Color(hex: 0x9C7A2E)],
                    center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 12
                ))
            )
            .overlay(Circle().strokeBorder(Color(hex: 0x7A5C1E).opacity(0.6), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
            .accessibilityHidden(true)
    }
}

/// A red rubber stamp pressed across the case, under the label.
private struct RubberStamp: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .tracking(2)
            .foregroundStyle(Theme.ribbon)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.ribbon, lineWidth: 1.5))
            .rotationEffect(.degrees(-10))
            .opacity(0.9)
            .accessibilityHidden(true)
    }
}

/// A brass bookend: everything after it on the shelf is finished.
private struct Bookend: View {
    var body: some View {
        Text("FINISHED")
            .font(.system(size: 8, weight: .heavy))
            .tracking(1.5)
            .foregroundStyle(Color(hex: 0x3B2A10))
            .fixedSize()
            .rotationEffect(.degrees(-90))
            .frame(width: 14, height: 120)
            .background(
                LinearGradient(colors: [Color(hex: 0x8A6A2A), Color(hex: 0xE2C578), Color(hex: 0x8A6A2A)], startPoint: .leading, endPoint: .trailing),
                in: .rect(topLeadingRadius: 7, topTrailingRadius: 7)
            )
            .shadow(color: .black.opacity(0.4), radius: 2, x: 1)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }
}

private struct ProtoRow: View {
    let item: ProtoBook
    let variant: String
    let library: Library

    @Environment(\.palette) private var palette

    private var isAudio: Bool { item.book.files.allSatisfy { $0.format == .audiobook } }
    private var finishedWord: String { isAudio ? "Listened" : "Finished" }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverImage(cover: nil, title: item.book.title, library: library)
                .frame(width: 56, height: 84)
                .saturation(variant == "B" && item.status.isFinished ? 0.2 : 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.book.title).serifTitle(18, relativeTo: .headline).foregroundStyle(palette.ink)
                Text(item.book.authors.formatted(.list(type: .and))).font(.subheadline).foregroundStyle(palette.inkSecondary)
                Text(BookFormats.labels(for: item.book.files).joined(separator: " · ")).font(.footnote).foregroundStyle(palette.inkSecondary)
                status.padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .paperCard(radius: 12)
        .opacity(variant == "B" && item.status.isFinished ? 0.6 : 1)
    }

    @ViewBuilder private var status: some View {
        switch item.status {
        case .untouched:
            EmptyView()
        case let .inProgress(value):
            HStack(spacing: 8) {
                ProgressBar(value: value, track: palette.inkSecondary.opacity(0.25))
                Text("\(value.formatted(.percent.precision(.fractionLength(0)))) \(isAudio ? "played" : "read")")
                    .font(.footnote).monospacedDigit().foregroundStyle(palette.inkSecondary).fixedSize()
            }
        case .finished:
            switch variant {
            case "A":
                Label(finishedWord, systemImage: "checkmark.seal.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.paperAction)
            default:
                Text(finishedWord).font(.footnote).foregroundStyle(palette.inkSecondary)
            }
        }
    }
}