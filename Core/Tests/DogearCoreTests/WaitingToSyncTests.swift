import DogearCore
import Testing

/// What Settings says is waiting for the Server: Positions and marks, each in its own words.
struct WaitingToSyncTests {
    @Test(arguments: [
        (0, 0, nil),
        (1, 0, "1 Position"),
        (2, 0, "2 Positions"),
        (0, 1, "1 mark"),
        (0, 3, "3 marks"),
        (2, 1, "2 Positions · 1 mark"),
        (1, 4, "1 Position · 4 marks"),
    ] as [(Int, Int, String?)])
    func waitingToSyncCountsPositionsAndMarks(
        positions: Int, marks: Int, summary: String?
    ) {
        let waiting = WaitingToSync(positions: positions, marks: marks)

        #expect(waiting.summary == summary)
        #expect(waiting.count == positions + marks)
    }
}
