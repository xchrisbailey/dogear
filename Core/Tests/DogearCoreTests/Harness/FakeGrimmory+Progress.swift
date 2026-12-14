import Foundation

/// The fake Server's app progress endpoint: one Shared position per Book.
extension FakeGrimmory {
    /// The Shared position the Server reports for `bookID`, from an `app-progress-*` fixture.
    func holdSharedPosition(bookID: Int, fixture: String) {
        state.withLock { $0.sharedPositions[bookID] = fixture }
    }

    /// The Reading status the Server holds for `bookID`, as another client reading or marking the
    /// Book would leave it. nil clears the one a mark set, leaving the fixture's own.
    func setReadingStatus(_ status: String?, of bookID: Int) {
        state.withLock { $0.readingStatus[bookID] = status }
    }

    /// Holds the next request to `method` under `pathPrefix` until the returned request is
    /// released, so the device can act again while it is out.
    func holdRequest(_ method: String, _ pathPrefix: String) -> HeldRequest {
        let held = HeldRequest()
        state.withLock { $0.heldRequests.append((method, pathPrefix, held)) }
        return held
    }

    static func progress(_ request: Request, state: inout State) -> FakeServer.Reply? {
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count == 6, parts.starts(with: ["api", "v1", "app", "books"]), parts[5] == "progress",
              let bookID = Int(parts[4])
        else { return nil }
        guard isAuthorized(request, state: state) else {
            return fixture("error-401-unauthenticated", status: 401)
        }
        switch request.method {
        case "GET":
            // The progress read carries the Reading status the Server holds: the one a mark set, or
            // the Book's own in the Library, which a reader with a status always has a row for.
            var json = json(state.sharedPositions[bookID] ?? "app-progress-empty", replacing: [:])
            let shelved = state.library.first { $0.id == bookID }?.detailJSON["readStatus"] as? String
            if let status = state.readingStatus[bookID] ?? shelved { json["readStatus"] = status }
            return .response(status: 200, body: try! JSONSerialization.data(withJSONObject: json))
        case "PUT":
            guard let percent = (request.json?["fileProgress"] as? [String: any Sendable])?["progressPercent"] as? Double
            else { return .response(status: 400, body: Data()) }
            // Every save works the Reading status out again from its percent, keeping a hand-set one
            // only where it would otherwise drop to Unread (Grimmory's `calculateReadStatus`).
            let held = state.readingStatus[bookID]
                ?? (json(state.sharedPositions[bookID] ?? "app-progress-empty", replacing: [:])["readStatus"] as? String)
            state.readingStatus[bookID] = switch percent {
            case 99.5...: "READ"
            case 0.1...: "READING"
            default: ["UNREAD", "UNSET", nil].contains(held) ? "UNREAD" : held
            }
            return .response(status: 200, body: Data())
        default: return nil
        }
    }
}
