import Foundation

extension SignInError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "That doesn't look like a Server address. Try something like https://grimmory.example."
        case .insecureAddress:
            "Dogear only uses plain http:// over Tailscale, which encrypts it already, so your password is never sent unencrypted. Use an https:// address, or your Server's Tailscale address."
        case .unreachable:
            "Couldn't reach a Server at that address. Check the address and that you're on the right network."
        case .notGrimmory:
            "Something answered at that address, but it isn't a Grimmory Server. Check the address."
        case .wrongCredentials:
            "Wrong username or password."
        case .rateLimited:
            "Too many failed sign-in attempts. Wait a few minutes and try again."
        case .defaultPassword:
            "This account still uses Grimmory's default password. Sign in to Grimmory in a browser, change your password, then come back."
        case .serverFailing:
            "Your Server ran into an error signing you in. Check its logs, or try again later."
        case .serverChanged:
            "The Server's responses have changed shape. Update Dogear."
        case .differentAccount:
            "This device is signed in to a different Server or account. Sign out first, then sign in."
        case .couldNotSaveSession:
            "Signed in, but couldn't save your sign-in on this device. Try again."
        }
    }
}

extension VersionWarning {
    public var message: String {
        switch self {
        case let .untested(serverVersion):
            "This Server runs Grimmory \(serverVersion). Dogear is tested with \(Session.testedServerVersion), so some things might misbehave."
        case .unknown:
            "Couldn't read this Server's Grimmory version. Dogear is tested with \(Session.testedServerVersion), so some things might misbehave."
        }
    }
}

extension ServerStatus {
    /// What to tell the reader, or nil when all is well. A changed Server matters more: going
    /// back online won't fix it.
    public var message: String? {
        if hasChanged { return RequestError.serverChanged.errorDescription }
        if !isReachable { return "Offline: can't reach your Server. Your saved library, Downloads and reading progress still work, and progress syncs once it's back." }
        return nil
    }
}

extension RequestError {
    /// Why marking a Book didn't take. Only an unreachable Server needs its own words: the Book
    /// keeps the status it had, rather than the library showing its saved copy.
    public var markDescription: String {
        switch self {
        case .unreachable:
            "Can't reach your Server, so the Book keeps the status it had. Try again when you're back online."
        default:
            errorDescription ?? ""
        }
    }
}

extension RequestError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .signedOut:
            "You're signed out."
        case .needsSignIn:
            "Your sign-in has expired. Sign in again to sync."
        case .unreachable:
            "Can't reach your Server. Showing your saved library."
        case .rateLimited:
            "Your Server is turning away requests for now. Try again in a few minutes."
        case .forbidden:
            "Your Grimmory account isn't allowed to do that. Ask your Server's admin for access."
        case .notFound:
            "This Book or Book file is no longer on your Server."
        case .serverChanged:
            "The Server's responses have changed shape. Update Dogear."
        }
    }
}

extension BookFile.Format {
    public var name: String {
        switch self {
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .audiobook: "Audiobook"
        case .mobi: "MOBI"
        case .azw3: "AZW3"
        case .fb2: "FB2"
        case .comic: "Comic"
        case .other: "Other"
        }
    }
}

extension ReadingStatus {
    /// The name the catalog card shows for the status. Unread and Unset are "Not started", as a
    /// Book with no status is: the reader hasn't begun it.
    public var name: String {
        switch self {
        case .unread, .unset: "Not started"
        case .reading: "Reading"
        case .reReading: "Re-reading"
        case .read: "Finished"
        case .partiallyRead: "Partially read"
        case .paused: "Paused"
        case .wontRead: "Won't read"
        case .abandoned: "Abandoned"
        }
    }
}

extension ReadingMark {
    public var name: String {
        switch self {
        case .finished: "Mark as Finished"
        case .listened: "Mark as Listened"
        case .unread: "Mark as Unread"
        }
    }
}

extension FormatProgress.Kind {
    public var name: String {
        switch self {
        case .read: "Read"
        case .listened: "Listened"
        }
    }
}

extension BookKind {
    public var name: String {
        switch self {
        case .all: "All"
        case .ebooks: "Books"
        case .audiobooks: "Audio"
        }
    }

    /// How a sentence names the format's Books: "No unread audiobooks here".
    var pluralName: String { self == .audiobooks ? "audiobooks" : "Books" }
}

extension LibraryFilter {
    /// What an empty Library says under the filter and format: "No unread audiobooks here".
    public func emptyTitle(showing kind: BookKind) -> String {
        switch self {
        case .all:
            switch kind {
            case .all: "Nothing here"
            case .ebooks: "No Books here"
            case .audiobooks: "No audiobooks here"
            }
        case .notFinished: "No unfinished \(kind.pluralName) here"
        case .unread: "No unread \(kind.pluralName) here"
        case .inProgress: "No \(kind.pluralName) in progress here"
        case .finished: "No finished \(kind.pluralName) here"
        }
    }

    /// Whether the filter is why a search that would otherwise show `results` Books shows none.
    public func hidesSearchResults(from results: Int) -> Bool { self != .all && results > 0 }
}

extension Navigation {
    /// The title for browsing `scope`.
    public func name(of scope: BookScope) -> String {
        switch scope {
        case .everything: "Library"
        case let .library(id): libraries.first { $0.id == id }?.name ?? "Library"
        case let .shelf(id): shelves.first { $0.id == id }?.name ?? "Library"
        }
    }
}

extension DownloadError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notAllowed:
            "Your Grimmory account isn't allowed to download."
        case .notSupported:
            "Dogear can't open this format, so it can't download it."
        case .couldNotSave:
            "Couldn't save the Download on this device. Check your free space."
        case let .request(error):
            error.errorDescription
        }
    }
}
