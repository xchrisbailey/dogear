import DogearCore

/// A mark the catalog card's buttons and the shelf's VoiceOver actions offer: the mark, and what it
/// does for the Book it's on.
struct OfferedMark: Identifiable {
    let mark: ReadingMark
    let perform: () -> Void

    var id: ReadingMark { mark }
}
