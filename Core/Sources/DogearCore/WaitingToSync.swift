import Foundation

/// What's waiting for the Server, as the Outbox indicator and Settings say it: the Positions and
/// marks it hasn't accepted yet, each counted in its own words.
public struct WaitingToSync: Sendable, Equatable {
    public var positions: Int
    public var marks: Int

    public init(positions: Int, marks: Int) {
        self.positions = positions
        self.marks = marks
    }

    public var count: Int { positions + marks }

    /// "2 Positions · 1 mark", or nil when nothing is waiting.
    public var summary: String? {
        guard count > 0 else { return nil }
        var parts: [String] = []
        if positions > 0 { parts.append(positions == 1 ? "1 Position" : "\(positions) Positions") }
        if marks > 0 { parts.append(marks == 1 ? "1 mark" : "\(marks) marks") }
        return parts.joined(separator: " · ")
    }
}
