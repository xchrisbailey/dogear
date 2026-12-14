import DogearCore
import Foundation

/// The fake Server's Reading status endpoint, which marks a Book finished or unread by hand.
extension FakeGrimmory {
    static func status(_ request: Request, state: inout State) -> FakeServer.Reply? {
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count == 6, parts.starts(with: ["api", "v1", "app", "books"]), parts[5] == "status",
              let bookID = Int(parts[4]), request.method == "PUT"
        else { return nil }
        guard isAuthorized(request, state: state) else {
            return fixture("error-401-unauthenticated", status: 401)
        }
        guard state.library.contains(where: { $0.id == bookID }) else {
            return fixture("error-404-book", status: 404)
        }
        // The Book has to exist before the body is read, as Grimmory checks it first.
        guard let status = request.json?["status"] as? String, ReadingStatus(rawValue: status) != nil else {
            return .response(status: 400, body: Data())
        }
        state.readingStatus[bookID] = status
        return .response(status: 200, body: Data())
    }
}
