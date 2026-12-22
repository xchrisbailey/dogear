@testable import Dogear
import Foundation
@preconcurrency import ReadiumNavigator
@preconcurrency import ReadiumShared
import Testing
import UIKit
import WebKit

/// Seam 2: resolving `Automatic` to explicit `.two`/`.one` keeps two side-by-side columns on an
/// iPhone Duo landscape viewport even at 150% text size, where Readium CSS's `20em` floor would
/// otherwise collapse back to a single centered column.
@MainActor
struct PageSpreadTests {
    @Test(.timeLimit(.minutes(3)))
    func resolvedTwoPageSpreadRendersTwoColumnsAtLargeTextSize() async throws {
        let reader = try await SizedReader(size: CGSize(width: 846, height: 650))

        guard let chapter = reader.publication.readingOrder.first(where: { $0.href == "OEBPS/text/chapter-2.xhtml" }) else {
            Issue.record("missing chapter-2.xhtml in LighthouseLedger fixture")
            return
        }
        #expect(await reader.navigator.go(to: chapter, options: NavigatorGoOptions(animated: false)))
        try await reader.waitForLocation(href: "OEBPS/text/chapter-2.xhtml")

        let twoColumnCheck = try await reader.waitForColumnCount("2")
        #expect(twoColumnCheck == "2")

        // Wait briefly for WebKit pagination to lay out the spread before inspecting paragraph rects.
        try await Task.sleep(for: .milliseconds(400))
        let halves = try await reader.evaluate("""
        (() => {
            const ps = Array.from(document.querySelectorAll('p'));
            let left = 0, right = 0;
            for (const p of ps) {
                const r = p.getBoundingClientRect();
                if (r.width === 0 || r.height === 0) continue;
                if (r.left >= 0 && r.left < 423) left++;
                else if (r.left >= 423 && r.left < 846) right++;
            }
            return { left, right };
        })()
        """) as? [String: Int]
        #expect((halves?["left"] ?? 0) > 0, "expected paragraphs on the left page, got \(String(describing: halves))")
        #expect((halves?["right"] ?? 0) > 0, "expected paragraphs on the right page, got \(String(describing: halves))")

        // Folding or rotating to portrait submits explicit `.one`.
        reader.navigator.submitPreferences(EPUBPreferences(columnCount: .auto, fontSize: 1.5).forNavigator(twoPages: false))
        let oneColumnCheck = try await reader.waitForColumnCount("1")
        #expect(oneColumnCheck == "1")
    }
}

@MainActor
private final class SizedReader: EPUBNavigatorDelegate {
    let publication: Publication
    let navigator: EPUBNavigatorViewController
    private let window: UIWindow
    private var currentHREF: String?

    init(size: CGSize) async throws {
        let folder = try #require(Bundle(for: OpenReader.self).url(forResource: "LighthouseLedger", withExtension: nil))
        let container = try await DirectoryContainer(directory: try #require(FileURL(url: folder)))
        publication = try await openEPUB(in: container, httpClient: DefaultHTTPClient())

        let preferences = EPUBPreferences(columnCount: .auto, fontSize: 1.5).forNavigator(twoPages: true)
        navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: nil,
            config: .init(preferences: preferences)
        )
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        navigator.delegate = self

        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()

        host.addChild(navigator)
        navigator.view.frame = CGRect(origin: .zero, size: size)
        navigator.view.autoresizingMask = []
        host.view.addSubview(navigator.view)
        navigator.didMove(toParent: host)

        for _ in 0 ..< 1200 where currentHREF == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(currentHREF != nil, "the navigator never showed a page")
    }

    func waitForLocation(href: String) async throws {
        for _ in 0 ..< 600 where currentHREF != href {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(currentHREF == href, "navigator never moved to \(href); at \(currentHREF ?? "nil")")
    }

    func evaluate(_ script: String) async throws -> Any? {
        var lastError: (any Error)?
        for _ in 0 ..< 80 {
            switch await navigator.evaluateJavaScript(script) {
            case let .success(value):
                return value is NSNull ? nil : value
            case let .failure(error):
                lastError = error
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    func waitForColumnCount(_ expected: String) async throws -> String? {
        var value: String?
        for _ in 0 ..< 60 {
            value = try await evaluate("getComputedStyle(document.documentElement).columnCount") as? String
            if value == expected { return value }
            try await Task.sleep(for: .milliseconds(100))
        }
        return value
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        currentHREF = locator.href.removingFragment().string
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}
}
