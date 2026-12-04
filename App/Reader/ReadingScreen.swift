import SwiftUI
import UIKit

/// How the screen behaves while a Book is open. Every choice is off until the reader turns it on
/// in Settings or the reader's sheet, because each one overrides something the system owns.
enum ScreenPreferences {
    static let keepAwakeKey = "reading.keepAwake"
    static let setsBrightnessKey = "reading.setsBrightness"
    static let brightnessKey = "reading.brightness"
    static let dimmingKey = "reading.dimming"

    static let defaultBrightness = 0.4
    /// Past this the page is too dark to read.
    static let maxDimming = 0.6
}

extension View {
    /// The reader's screen choices, applied while this view is on screen and undone when it
    /// goes. The home indicator hides with the reader's controls, as the status bar does.
    func readingScreen(showsControls: Bool) -> some View {
        modifier(ReadingScreen(showsControls: showsControls))
    }
}

private struct ReadingScreen: ViewModifier {
    let showsControls: Bool

    @AppStorage(ScreenPreferences.keepAwakeKey) private var keepAwake = false
    @AppStorage(ScreenPreferences.setsBrightnessKey) private var setsBrightness = false
    @AppStorage(ScreenPreferences.brightnessKey) private var brightness = ScreenPreferences.defaultBrightness
    @AppStorage(ScreenPreferences.dimmingKey) private var dimming = 0.0
    @Environment(\.scenePhase) private var scenePhase
    @State private var backlight = Backlight()

    func body(content: Content) -> some View {
        content
            .overlay {
                if dimming > 0 {
                    Color.black.opacity(dimming)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .persistentSystemOverlays(showsControls ? .automatic : .hidden)
            .onAppear(perform: apply)
            .onDisappear(perform: undo)
            .onChange(of: keepAwake) { apply() }
            .onChange(of: setsBrightness) { apply() }
            .onChange(of: brightness) { apply() }
            .onChange(of: scenePhase) { _, phase in
                // iOS leaves a changed brightness in place for other apps, so hand it back on the
                // way out and take it again on return.
                switch phase {
                case .active: apply()
                case .background: undo()
                default: break
                }
            }
    }

    private func apply() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake
        if setsBrightness { backlight.set(brightness) } else { backlight.restore() }
    }

    private func undo() {
        UIApplication.shared.isIdleTimerDisabled = false
        backlight.restore()
    }
}

/// The screen's brightness, remembering the system's own setting so it can be put back.
@MainActor
private final class Backlight {
    private var original: CGFloat?
    private var applied: CGFloat?

    private var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }

    func set(_ value: Double) {
        guard let screen else { return }
        if original == nil { original = screen.brightness }
        applied = value
        screen.brightness = value
    }

    /// Leaves the brightness alone if the reader moved it themselves (Control Center) since we
    /// set it: their latest choice wins over the one from before the Book opened.
    func restore() {
        guard let original, let applied, let screen else { return }
        if abs(screen.brightness - applied) < 0.01 { screen.brightness = original }
        self.original = nil
        self.applied = nil
    }
}
