import Foundation
import TearHost

struct QueuedMarksState: Sendable, Codable {
    var step = -1
    var ops: [String] = []
    /// Readings recorded this step, by Book file.
    var recorded: [String: [Int]] = [:]
    /// The newest reading recorded on this device, by Book file.
    var newestRecorded: [String: Int] = [:]
    /// The Reading statuses the device has written into each Book's cached copy, by Book. The
    /// replies arrive in the step's action order, which needn't be the order the cache was written,
    /// so the cache's status is checked against what was written rather than against one reply.
    var written: [String: Set<String>] = [:]
    /// A web read overlapped a flush at some point, so a push may race it.
    var webReadRacedFlush = false
    var signedOut = false
    /// The Server was down for some of this round, so a mark may be waiting for it.
    var outage = false
}

/// Marks queued on the device driven through marks, Position records, Outbox flushes, reading and
/// marking on the web, outages and signing out, several at a time.
struct QueuedMarksTest: TearTest {
    typealias State = QueuedMarksState
    typealias Action = OutboxAction

    func info() -> TestInfo {
        TestInfo(
            id: "queued-marks",
            description: "Marks made on the device against a Server the web reader also writes",
            maxSteps: 10,
            hosts: ["positions"],
            concurrency: 3
        )
    }

    func hosts() -> [String: AnyTearHost] {
        ["positions": AnyTearHost(PositionsApp.self)]
    }

    func state() -> QueuedMarksState { QueuedMarksState() }

    func choices(_ w: World<QueuedMarksState>) -> [Choice<OutboxAction>] {
        [
            .generated(name: "record", gen: g.object(["op": "record", "file": g.int(1, 2)]), weight: 4),
            .generated(name: "mark", gen: g.object(
                ["op": "mark", "file": g.int(1, 2), "status": g.element(["READ", "UNREAD"])]
            ), weight: 4),
            .exact(OutboxAction(op: "flush"), weight: 3),
            .generated(name: "webMark", gen: g.object(
                ["op": "webMark", "file": g.int(1, 2), "status": g.element(["READ", "UNREAD", "PAUSED"])]
            ), weight: 2),
            .generated(name: "webRead", gen: g.object(["op": "webRead", "file": g.int(1, 2)]), weight: 1),
            .exact(OutboxAction(op: "serverDown"), weight: 1),
            .exact(OutboxAction(op: "serverUp"), weight: 1),
            .exact(OutboxAction(op: "signOut"), weight: 1),
        ]
    }

    func act(_ w: inout World<QueuedMarksState>, _ action: OutboxAction) throws {
        if w.state.step != w.step {
            w.state.step = w.step
            w.state.ops = []
            w.state.recorded = [:]
        }
        w.state.ops.append(action.op)
        switch action.op {
        case "signOut": w.state.signedOut = true
        case "serverDown": w.state.outage = true
        case "serverUp": w.state.outage = false
        default: break
        }
        if w.state.ops.contains("webRead") && w.state.ops.contains("flush") {
            w.state.webReadRacedFlush = true
        }
        _ = w.send("positions", action)
    }

    func reply(_ w: inout World<QueuedMarksState>, _ sent: Sent, _ reply: JSONValue) throws {
        let reply = try decodeJSON(reply, as: OutboxReply.self)
        switch reply.op {
        case "record":
            if let file = reply.file, let n = reply.n, reply.error == nil {
                w.state.recorded[String(file), default: []].append(n)
                w.state.newestRecorded[String(file)] = max(w.state.newestRecorded[String(file)] ?? 0, n)
            }
        case "mark":
            // A mark the Server took, or a Book whose status it changed, is what the cache shows.
            if let file = reply.file, let status = reply.status {
                w.state.written[String(Books.bookID(file: file)), default: []].insert(status)
            }
        case "flush":
            for accepted in reply.accepted ?? [] {
                w.state.written[String(accepted.book), default: []].insert(accepted.status)
            }
        default:
            break
        }
    }

    func check(_ w: World<QueuedMarksState>) throws {
        let seen = w.app("positions", PositionsApp.self).inspect()
        let latest = Dictionary(seen.latest.map { ($0.file, $0) }, uniquingKeysWith: { a, _ in a })
        let ops = w.state.ops

        // Signing out with nothing but flushes, marks and reading beside it: every order of the
        // round ends with nothing on the device, marks included.
        if ops.contains("signOut"), ops.allSatisfy({ ["signOut", "flush", "mark", "webMark", "webRead", "serverDown", "serverUp"].contains($0) }) {
            try assert(
                seen.latest.isEmpty && seen.outbox.isEmpty && seen.marks.isEmpty && seen.cached.isEmpty,
                "signed-out-leaves-nothing",
                "after \(ops): latest \(seen.latest.count), outbox \(seen.outbox.count), marks \(seen.marks.count), cached \(seen.cached.count)"
            )
        }

        // Later one wins: a mark is never waiting when reading it couldn't know about has happened
        // since it, as the Server would take that save in after the mark.
        if !w.state.signedOut {
            for mark in seen.marks {
                guard let held = latest[mark.book], held.at >= mark.at else { continue }
                throw TestFailure.assert(
                    "no-mark-older-than-reading",
                    "Book \(mark.book): mark made at \(mark.at) still waits, but reading \(held.n ?? -1) was recorded at \(held.at)"
                )
            }
        }

        // A mark the Server accepted, or one made online, is what the cached Book shows, which is
        // what the shelf, its filter and the catalog card read. No write is lost, and the cache
        // never shows a status the Server didn't confirm.
        if !w.state.signedOut {
            let cached = Dictionary(
                seen.cached.compactMap { entry in entry.status.map { (String(entry.book), $0) } },
                uniquingKeysWith: { a, _ in a }
            )
            for (book, written) in w.state.written {
                let shown = cached[book]
                try assert(
                    shown.map({ written.contains($0) }) ?? false, "accepted-mark-shown",
                    "Book \(book): the cache shows \(shown ?? "no status"), but the device wrote \(written.sorted())"
                )
            }
        }

        // Newest wins on the device: an Outbox entry is never newer than the Position the reader
        // would open at.
        if !w.state.signedOut {
            for entry in seen.outbox {
                guard let held = latest[entry.file], held.at >= entry.at else {
                    throw TestFailure.assert(
                        "outbox-not-ahead-of-latest",
                        "Book file \(entry.file): Outbox holds reading \(entry.n ?? -1) at \(entry.at)"
                    )
                }
            }

            // A reading recorded this step is the newest anywhere, so it's where the reader is.
            if !ops.contains("webRead") {
                for (file, ns) in w.state.recorded where ns.count == 1 {
                    let now = latest[Int(file)!]?.n
                    try assert(now == ns[0], "recorded-is-latest", "Book file \(file): recorded \(ns[0]) after \(ops), latest is \(now.map(String.init) ?? "none")")
                }
            }

            // A Stale entry is dropped, never pushed over newer reading (ADR 0002).
            if !w.state.webReadRacedFlush {
                try assert(seen.stalePushes.isEmpty, "no-stale-push", "pushed readings \(seen.stalePushes) over newer reading")
            }
        }
    }
}
