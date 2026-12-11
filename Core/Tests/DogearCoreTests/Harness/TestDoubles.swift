import DogearCore
import Foundation
import Synchronization

final class TestClock: WallClock {
    private let current: Mutex<Date>

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = Mutex(start)
    }

    func now() -> Date { current.withLock { $0 } }
    func advance(by seconds: TimeInterval) { current.withLock { $0 += seconds } }
}

/// A request the fake Server holds until released, so a reply arrives while the device records
/// a newer Position or signs out.
final class HeldRequest: @unchecked Sendable {
    private let arrived = Mutex(false)
    private let releaseGate = DispatchSemaphore(value: 0)

    var hasArrived: Bool { arrived.withLock { $0 } }

    /// Parks the request until `release()`, which the test calls from its own thread.
    func arriveAndWait() {
        arrived.withLock { $0 = true }
        releaseGate.wait()
    }

    func release() { releaseGate.signal() }

    /// Waits for the request to be out, so the test's next step happens while it is.
    func waitUntilArrived() async {
        while !hasArrived { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

/// Stands in for the Keychain, which needs entitlements `swift test` doesn't have.
/// Share one instance between two `Account`s to simulate a relaunch.
final class InMemoryTokenStore: TokenStore {
    private let stored = Mutex<Session?>(nil)

    var session: Session? { stored.withLock { $0 } }

    func load() -> Session? { session }
    func save(_ session: Session) throws { stored.withLock { $0 = session } }
    func clear() { stored.withLock { $0 = nil } }
}

/// Suspends each transfer inside `start` until the test cancels it, so a remove can land while
/// a transfer is still starting. Once anything has been cancelled, later starts return at once,
/// as a transfer the app has already cancelled would.
final class PausedTransport: DownloadTransport {
    struct State {
        var started: [String] = []
        var cancelled: [String] = []
        var waiting: [String: CheckedContinuation<Void, Never>] = [:]
    }

    let starts: AsyncStream<DownloadTransfer>
    private let signal: AsyncStream<DownloadTransfer>.Continuation
    private let state = Mutex(State())

    init() {
        (starts, signal) = AsyncStream<DownloadTransfer>.makeStream()
    }

    var started: [String] { state.withLock { $0.started } }

    /// Started, and never cancelled since.
    var running: [String] {
        state.withLock { state in state.started.filter { !state.cancelled.contains($0) } }
    }

    func start(_ transfer: DownloadTransfer) async {
        let blocked = state.withLock { state in
            state.started.append(transfer.id)
            return state.cancelled.isEmpty
        }
        signal.yield(transfer)
        guard blocked else { return }
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                guard state.cancelled.isEmpty else { return true }
                state.waiting[transfer.id] = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func cancel(_ transferIDs: [String]) async {
        let waiting = state.withLock { state in
            var waiting: [CheckedContinuation<Void, Never>] = []
            for id in transferIDs {
                state.cancelled.append(id)
                if let continuation = state.waiting.removeValue(forKey: id) { waiting.append(continuation) }
            }
            return waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func runningTransferIDs() async -> [String] { running }
}

/// Stands in for the Keychain's saved password, like `InMemoryTokenStore`.
final class InMemoryPasswordStore: PasswordStore {
    private let stored = Mutex<SavedLogin?>(nil)

    var login: SavedLogin? { stored.withLock { $0 } }

    func load() -> SavedLogin? { login }
    func save(_ login: SavedLogin) throws { stored.withLock { $0 = login } }
    func clear() { stored.withLock { $0 = nil } }
}
