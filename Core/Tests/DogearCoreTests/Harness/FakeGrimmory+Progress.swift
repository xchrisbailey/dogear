import Foundation

/// The fake Server's app progress endpoint: one Shared position per Book.
extension FakeGrimmory {
    /// The Shared position the Server reports for `bookID`, from an `app-progress-*` fixture.
    func holdSharedPosition(bookID: Int, fixture: String) {
        state.withLock { $0.sharedPositions[bookID] = fixture }
    }

    /// Holds the next request to `method` under `pathPrefix` until the returned request is
    /// released, so the device can act again while it is out.
    func holdRequest(_ method: String, _ pathPrefix: String) -> HeldRequest {
        let held = HeldRequest()
        state.withLock { $0.heldRequests.append((method, pathPrefix, held)) }
        return held
    }

    static func progress(_ request: Request, state: State) -> FakeServer.Reply? {
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count == 6, parts.starts(with: ["api", "v1", "app", "books"]), parts[5] == "progress",
              let bookID = Int(parts[4])
        else { return nil }
        guard isAuthorized(request, state: state) else {
            return fixture("error-401-unauthenticated", status: 401)
        }
        switch request.method {
        case "GET": return fixture(state.sharedPositions[bookID] ?? "app-progress-empty")
        case "PUT": return .response(status: 200, body: Data())
        default: return nil
        }
    }
}
