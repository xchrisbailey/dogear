import DogearCore
import Foundation
import Synchronization

/// Device and Server time on one clock (ADR 0002 accepts drift), moving 10 ms on every read so
/// no two Positions share a time, as with a real clock.
final class TickingClock: WallClock {
    private let current = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    func now() -> Date {
        current.withLock { $0 += 0.01; return $0 }
    }
}

/// Grimmory's app progress endpoint: one Shared position per Book and format, stamped with
/// Server time on every write like the real one, which ignores the client's time.
final class FakeProgressServer: Sendable {
    struct Held: Sendable {
        var cfi: String?
        var href: String?
        var page: Int?
        var percentage: Double
        var updatedAt: Date
        /// Whether the web reader read this, rather than this device pushing it.
        var isWebRead: Bool
    }

    /// A Position the Server held before a push, and where it was read.
    struct HeldReading: Sendable {
        var at: Date
        var isWebRead: Bool
    }

    struct Push: Sendable {
        var bookID: Int
        var n: Int?
        var heldBefore: HeldReading?
    }

    private struct State {
        var epub: [Int: Held] = [:]
        var pdf: [Int: Held] = [:]
        var pushes: [Push] = []
    }

    static let address = URL(string: "https://grimmory.example")!
    private let state = Mutex(State())
    let clock: TickingClock

    init(clock: TickingClock) {
        self.clock = clock
    }

    var pushes: [Push] { state.withLock { $0.pushes } }

    /// Reading done in the web reader: the Shared position moves, stamped now.
    func webRead(bookID: Int, location: Position.Location) {
        let now = clock.now()
        state.withLock { state in
            switch location {
            case let .epub(l):
                state.epub[bookID] = Held(
                    cfi: l.cfi, href: l.href, percentage: l.throughBook * 100, updatedAt: now, isWebRead: true
                )
            case let .pdf(l):
                state.pdf[bookID] = Held(
                    page: l.page, percentage: l.throughBook * 100, updatedAt: now, isWebRead: true
                )
            case .audiobook:
                break
            }
        }
    }

    func handle(_ request: URLRequest, body: Data?) -> (Int, Data) {
        let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)
        guard parts.count == 6, parts[5] == "progress", let bookID = Int(parts[4]) else { return (404, Data()) }
        if request.httpMethod == "PUT" {
            return (put(bookID: bookID, body: body), Data())
        }
        return state.withLock { state in
            var out: [String: Any] = [:]
            if let e = state.epub[bookID] {
                out["epubProgress"] = ["cfi": e.cfi as Any, "href": e.href as Any, "percentage": e.percentage, "updatedAt": Self.stamp(e.updatedAt)]
            }
            if let p = state.pdf[bookID] {
                out["pdfProgress"] = ["page": p.page as Any, "percentage": p.percentage, "updatedAt": Self.stamp(p.updatedAt)]
            }
            return (200, try! JSONSerialization.data(withJSONObject: out))
        }
    }

    private func put(bookID: Int, body: Data?) -> Int {
        guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let progress = json["fileProgress"] as? [String: Any],
              let bookFileID = progress["bookFileId"] as? Int,
              let percent = progress["progressPercent"] as? Double
        else { return 400 }
        let data = progress["positionData"] as? String
        let now = clock.now()
        return state.withLock { state in
            let isPDF = bookFileID == Books.pdfFile
            let previous = isPDF ? state.pdf[bookID] : state.epub[bookID]
            state.pushes.append(Push(
                bookID: bookID, n: Books.n(positionData: data),
                heldBefore: previous.map { HeldReading(at: $0.updatedAt, isWebRead: $0.isWebRead) }
            ))
            if isPDF {
                state.pdf[bookID] = Held(
                    page: data.flatMap { Int($0) }, percentage: percent, updatedAt: now, isWebRead: false
                )
            } else {
                state.epub[bookID] = Held(
                    cfi: data, href: progress["positionHref"] as? String, percentage: percent, updatedAt: now, isWebRead: false
                )
            }
            return 200
        }
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    }

    /// A URLSession answered by this fake.
    func session() -> URLSession {
        fakeSession { [self] request, body in handle(request, body: body) }
    }
}

/// A URLSession whose requests `handler` answers, after a round trip's delay.
func fakeSession(_ handler: @escaping FakeProtocol.Handler) -> URLSession {
    let id = UUID().uuidString
    FakeProtocol.handlers.withLock { $0[id] = handler }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FakeProtocol.self]
    config.httpAdditionalHeaders = [FakeProtocol.header: id]
    return URLSession(configuration: config)
}

final class FakeProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data?) -> (Int, Data)
    static let handlers = Mutex<[String: Handler]>([:])
    static let header = "X-Fake-Server"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.header) ?? ""
        guard let handler = Self.handlers.withLock({ $0[id] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        // A real round trip takes time, so other work on the device runs while a request is out.
        Thread.sleep(forTimeInterval: 0.005)
        let (status, body) = handler(request, Self.body(of: request))
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    // URLSession moves httpBody into a stream before it reaches a URLProtocol.
    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

final class FixedTokenStore: TokenStore {
    private let stored: Mutex<Session?>

    init(_ session: Session) { stored = Mutex(session) }

    func load() -> Session? { stored.withLock { $0 } }
    func save(_ session: Session) throws { stored.withLock { $0 = session } }
    func clear() { stored.withLock { $0 = nil } }
}