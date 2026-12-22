/// The reader's choice of one or two pages side by side in paged mode.
public enum PageSpreadChoice: Sendable, Equatable, CaseIterable {
    /// Two pages when the reader is wide and landscape (or spans a vertical fold on iPhone Duo);
    /// one page otherwise.
    case automatic
    case one
    case two
}

/// Resolves whether a paged Book shows two pages side by side, so Dogear submits a concrete
/// column count to Readium rather than relying on Readium CSS's `20em` floor (which silently
/// collapses back to one column at larger text sizes while Dogear still draws a middle spine).
public struct ReaderSpread: Sendable, Equatable {
    /// Minimum height for automatic two-page spreads without a vertical fold, matching Readium
    /// CSS's `30em` floor so short phone landscape screens stay single-page.
    public static let minAutomaticHeight = 480.0
    /// Minimum width for automatic two-page spreads.
    public static let minAutomaticWidth = 560.0

    public let showsTwoPages: Bool

    public init(
        choice: PageSpreadChoice,
        scrolls: Bool,
        width: Double,
        height: Double,
        isWide: Bool,
        fold: Fold?
    ) {
        guard !scrolls else {
            showsTwoPages = false
            return
        }
        switch choice {
        case .one:
            showsTwoPages = false
        case .two:
            showsTwoPages = true
        case .automatic:
            guard width > height, width >= Self.minAutomaticWidth else {
                showsTwoPages = false
                return
            }
            if let fold, fold.direction == .upAndDown {
                showsTwoPages = true
            } else {
                showsTwoPages = isWide && height >= Self.minAutomaticHeight
            }
        }
    }
}
