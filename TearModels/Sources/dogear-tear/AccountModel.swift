import DogearCore
import Foundation
import Synchronization
import TearHost

struct AccountAction: Codable, Sendable, Equatable {
    var op: String
}

struct AccountReply: Codable, Sendable {
    var op: String
    var status: Int?
    var error: String?
}

/// Grimmory's tokens: access tokens expire, and a refresh rotates the refresh token, revoking
/// the one presented. Every token issued is remembered, so a revoked one presented again shows.
final class FakeTokenServer: Sendable {
    private struct State {
        var issued = 0
        var validAccess: Set<String> = ["access-0"]
        var validRefresh: Set<String> = ["refresh-0"]
        var rotated: Set<String> = []
        var reusedRefresh: [String] = []
    }

    private let state = Mutex(State())

    var reusedRefresh: [String] { state.withLock { $0.reusedRefresh } }

    /// Every access token issued so far stops working, as after its 2 h lifetime.
    func expireAccessTokens() {
        state.withLock { $0.validAccess = [] }
    }

    func handle(_ request: URLRequest, body: Data?) -> (Int, Data) {
        let path = request.url?.path ?? ""
        return state.withLock { state in
            if path.hasSuffix("auth/refresh") {
                let sent = body.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }?["refreshToken"] ?? ""
                guard state.validRefresh.remove(sent) != nil else {
                    if state.rotated.contains(sent) { state.reusedRefresh.append(sent) }
                    return (401, Data(#"{"message":"Invalid credentials","status":401}"#.utf8))
                }
                state.rotated.insert(sent)
                state.issued += 1
                let access = "access-\(state.issued)", refresh = "refresh-\(state.issued)"
                state.validAccess.insert(access)
                state.validRefresh.insert(refresh)
                return (200, Data(#"{"accessToken":"\#(access)","expires":7200,"refreshToken":"\#(refresh)"}"#.utf8))
            }
            let token = (request.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: "")
            return state.validAccess.contains(token) ? (200, Data("{}".utf8)) : (401, Data("{}".utf8))
        }
    }
}

/// The real Account over the fake token endpoints, one per trial.
final class AccountApp: TearHostApp, @unchecked Sendable {
    typealias Action = AccountAction
    typealias Reply = AccountReply
    typealias Snap = JSONValue

    let server = FakeTokenServer()
    let account: Account

    init(ctx: HostCtx) throws {
        let session = Session(
            server: FakeProgressServer.address, username: "reader", accessToken: "access-0", refreshToken: "refresh-0",
            accessTokenExpiresAt: .distantFuture, serverVersion: Session.testedServerVersion
        )
        let server = server
        account = Account(urlSession: fakeSession { server.handle($0, body: $1) }, tokenStore: FixedTokenStore(session))
    }

    func perform(_ a: AccountAction) async -> AccountReply {
        var reply = AccountReply(op: a.op)
        switch a.op {
        case "request":
            do {
                reply.status = try await account.send(URLRequest(url: FakeProgressServer.address.appending(path: "api/v1/app/users/me"))).status
            } catch {
                reply.error = "\(error)"
            }
        case "expire":
            server.expireAccessTokens()
        default:
            reply.error = "unknown op \(a.op)"
        }
        return reply
    }

    func act(_ action: AccountAction, ctx: HostCtx) throws -> AccountReply {
        try round([action], ctx: ctx)[0]
    }

    /// As PositionsApp.round: own tasks, started in the round's order 1 ms apart.
    func round(_ actions: [AccountAction], ctx: HostCtx) throws -> [AccountReply] {
        let replies = Box<[Int: AccountReply]>([:])
        let group = DispatchGroup()
        for (i, action) in actions.enumerated() {
            if i > 0 { Thread.sleep(forTimeInterval: 0.001) }
            group.enter()
            Task.detached {
                let reply = await self.perform(action)
                replies.update { $0[i] = reply }
                group.leave()
            }
        }
        group.wait()
        let done = replies.value
        return actions.indices.map { done[$0]! }
    }

    func needsSignIn() -> Bool {
        let account = account
        return block { await account.session?.needsSignIn ?? true }
    }
}

/// Requests racing access-token expiry, three at a time: the refresh is single-flight, so a
/// rotated refresh token is never presented again and the reader stays signed in.
struct AccountTest: TearTest {
    typealias State = Void
    typealias Action = AccountAction

    func info() -> TestInfo {
        TestInfo(id: "account-refresh", description: "Requests racing token expiry and refresh", maxSteps: 8, hosts: ["account"], concurrency: 3)
    }

    func hosts() -> [String: AnyTearHost] {
        ["account": AnyTearHost(AccountApp.self)]
    }

    func choices(_ w: World<Void>) -> [Choice<AccountAction>] {
        [.exact(AccountAction(op: "request"), weight: 4), .exact(AccountAction(op: "expire"), weight: 2)]
    }

    func act(_ w: inout World<Void>, _ action: AccountAction) throws {
        _ = w.send("account", action)
    }

    func reply(_ w: inout World<Void>, _ sent: Sent, _ reply: JSONValue) throws {
        let reply = try decodeJSON(reply, as: AccountReply.self)
        if reply.op == "request" {
            try assert(reply.status == 200, "request-succeeds", "answered \(reply.status.map(String.init) ?? reply.error ?? "nothing")")
        }
    }

    func check(_ w: World<Void>) throws {
        let app = w.app("account", AccountApp.self)
        try assert(app.server.reusedRefresh.isEmpty, "refresh-token-used-once", "presented rotated refresh tokens \(app.server.reusedRefresh)")
        try assert(!app.needsSignIn(), "stays-signed-in", "the account needs signing in again")
    }
}