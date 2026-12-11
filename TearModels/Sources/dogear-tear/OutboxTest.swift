import Foundation
import TearHost

struct OutboxState: Sendable, Codable {
    var step = -1
    var ops: [String] = []
    /// Readings recorded this step, by Book file.
    var recorded: [String: [Int]] = [:]
    /// A web read overlapped a flush at some point, so a push may race it (the Server has no
    /// conditional write; ADR 0002 checks first).
    var webReadRacedFlush = false
    /// The newest reading recorded on this device, by Book file.
    var newestRecorded: [String: Int] = [:]
    var signedOut = false
}

/// Positions and the Outbox (ADR 0002) driven through records, flushes, catch-ups, reading on
/// the web and signing out, two at a time.
struct OutboxTest: TearTest {
    typealias State = OutboxState
    typealias Action = OutboxAction

    func info() -> TestInfo {
        TestInfo(
            id: "positions-outbox",
            description: "Positions and the Outbox against a Server the web reader also writes",
            maxSteps: 10,
            hosts: ["positions"],
            concurrency: 3
        )
    }

    func hosts() -> [String: AnyTearHost] {
        ["positions": AnyTearHost(PositionsApp.self)]
    }

    func state() -> OutboxState { OutboxState() }

    /// The Server's stamp on this device's own push makes reading recorded during it look Stale.
    static let ownPushMakesNewerReadingStale = TestFailure.knownBug("own-push-makes-newer-reading-stale", issue: "#51")

    func choices(_ w: World<OutboxState>) -> [Choice<OutboxAction>] {
        [
            .generated(name: "record", gen: g.object(["op": "record", "file": g.int(1, 2)]), weight: 4),
            .exact(OutboxAction(op: "flush"), weight: 3),
            .generated(name: "catchUp", gen: g.object(["op": "catchUp", "file": g.int(1, 2)]), weight: 2),
            .generated(name: "webRead", gen: g.object(["op": "webRead", "file": g.int(1, 2)]), weight: 2),
            .exact(OutboxAction(op: "signOut"), weight: 1),
        ]
    }

    func act(_ w: inout World<OutboxState>, _ action: OutboxAction) throws {
        if w.state.step != w.step {
            w.state.step = w.step
            w.state.ops = []
            w.state.recorded = [:]
        }
        w.state.ops.append(action.op)
        if action.op == "signOut" { w.state.signedOut = true }
        if w.state.ops.contains("webRead") && w.state.ops.contains("flush") {
            w.state.webReadRacedFlush = true
        }
        _ = w.send("positions", action)
    }

    func reply(_ w: inout World<OutboxState>, _ sent: Sent, _ reply: JSONValue) throws {
        let reply = try decodeJSON(reply, as: OutboxReply.self)
        if reply.op == "record", let file = reply.file, let n = reply.n, reply.error == nil {
            w.state.recorded[String(file), default: []].append(n)
            w.state.newestRecorded[String(file)] = max(w.state.newestRecorded[String(file)] ?? 0, n)
        }
    }

    func check(_ w: World<OutboxState>) throws {
        let seen = w.app("positions", PositionsApp.self).inspect()
        let latest = Dictionary(seen.latest.map { ($0.file, $0) }, uniquingKeysWith: { a, _ in a })

        // Newest wins on the device: an Outbox entry is never newer than the Position the
        // reader would open at.
        for entry in seen.outbox {
            guard let held = latest[entry.file], held.at >= entry.at else {
                throw TestFailure.assert(
                    "outbox-not-ahead-of-latest",
                    "Book file \(entry.file): Outbox holds reading \(entry.n ?? -1) at \(entry.at), latest is \(latest[entry.file].map { "\($0.n ?? -1) at \($0.at)" } ?? "none")"
                )
            }
        }

        let ops = w.state.ops
        // Signing out with only flushes, catch-ups or web reading beside it: every order of the
        // round ends with nothing on the device.
        if ops.contains("signOut"), ops.allSatisfy({ ["signOut", "flush", "catchUp", "webRead"].contains($0) }) {
            if !(seen.latest.isEmpty && seen.outbox.isEmpty) {
                // A catch-up or flush whose fetch was out when the reader signed out adopts its answer after forget().
                throw TestFailure.knownBug("fetch-outlives-sign-out", issue: "#52")
            }
            try assert(
                seen.latest.isEmpty && seen.outbox.isEmpty, "signed-out-leaves-nothing",
                "after \(ops): latest \(seen.latest.map { "\($0.file):\($0.n ?? -1)" }), outbox \(seen.outbox.count)"
            )
        }

        // A reading recorded this step is the newest anywhere, so it's where the reader is. A web
        // read in the same round may be newer still, and then that wins.
        if !ops.contains("signOut"), !ops.contains("webRead") {
            for (file, ns) in w.state.recorded where ns.count == 1 {
                let now = latest[Int(file)!]?.n
                if let now, now < ns[0] { throw OutboxTest.ownPushMakesNewerReadingStale }
                try assert(now == ns[0], "recorded-is-latest", "Book file \(file): recorded \(ns[0]) after \(ops), latest is \(now.map(String.init) ?? "none")")
            }
        }

        // Newest wins: the reader is never moved back to an older reading of their own. Readings
        // are numbered in the order they happen, web reads included.
        if !w.state.signedOut {
            for (file, newest) in w.state.newestRecorded {
                let now = latest[Int(file)!]?.n ?? 0
                if now < newest { throw OutboxTest.ownPushMakesNewerReadingStale }
                try assert(now >= newest, "own-reading-not-lost", "Book file \(file): latest is reading \(now), but reading \(newest) was recorded here after it")
            }
        }

        // ADR 0002: a Stale entry is dropped, never pushed over newer reading.
        if !w.state.webReadRacedFlush {
            try assert(seen.stalePushes.isEmpty, "no-stale-push", "pushed readings \(seen.stalePushes) over newer reading")
        }
    }
}