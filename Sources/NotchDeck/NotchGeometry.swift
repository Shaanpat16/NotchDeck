import AppKit

/// Fixed layout numbers for the notch surface.
enum Layout {
    /// Width of the concave flare on each top corner of the notch shape.
    static let flare: CGFloat = 10
    /// Corner radius of the bottom corners.
    static let bottomRadius: CGFloat = 14

    /// Extra body width on each side of the physical notch while collapsed
    /// and music is playing (that's where art + bars live).
    static let peekWidth: CGFloat = 34

    static let openWidth: CGFloat = 690
    static let openHeight: CGFloat = 208

    /// Tabs that need room to work in.
    static let wideWidth: CGFloat = 780
    static let terminalHeight: CGFloat = 340
    static let claudeHeight: CGFloat = 320
    static let clipboardHeight: CGFloat = 330
    static let deskHeight: CGFloat = 320

    static let hudExtraHeight: CGFloat = 42

    /// Breathing room between the drawn body and the window edge, so shadows
    /// and springy overshoot are not clipped.
    static let windowPadding: CGFloat = 24
}

/// Where the notch is and how big it is on the current display.
struct NotchMetrics: Equatable {
    var screenFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var hasRealNotch: Bool

    static func current() -> NotchMetrics {
        // Prefer a screen that actually has a notch; otherwise the main screen.
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        let screen = notched ?? NSScreen.main ?? NSScreen.screens.first

        guard let screen else {
            return NotchMetrics(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                notchWidth: 200, notchHeight: 32, hasRealNotch: false)
        }

        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            // Sanity clamp — a bogus value here would put the panel off-screen.
            let clamped = (width > 60 && width < screen.frame.width * 0.6) ? width : 200
            return NotchMetrics(screenFrame: screen.frame,
                                notchWidth: clamped,
                                notchHeight: max(screen.safeAreaInsets.top, 30),
                                hasRealNotch: true)
        }

        // No notch (external display, Air, iMac): draw a virtual one that hangs
        // just below the menu bar so the app is still usable.
        return NotchMetrics(screenFrame: screen.frame,
                            notchWidth: 200,
                            notchHeight: 32,
                            hasRealNotch: false)
    }
}
