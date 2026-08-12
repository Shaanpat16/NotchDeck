import SwiftUI
import AppKit

/// Every animation in the app, in one place.
///
/// Scattered `.easeOut(duration: 0.18)` calls are how an interface ends up
/// feeling subtly inconsistent — two panels that should move together drift
/// apart, and nothing is tunable without a search-and-replace. Naming the
/// curves by *purpose* rather than by shape also makes the right choice
/// obvious at the call site: a panel expands, a value ticks, a HUD fades.
///
/// Reduce Motion is honoured throughout. That setting means "don't animate
/// position and scale", not "make it instant" — cutting straight to the final
/// state loses the sense of where something came from. So the reduced variants
/// keep a short cross-fade instead.
enum Motion {

    /// Read once per access rather than cached: the user can change this in
    /// System Settings while the app is running, and an interface that keeps
    /// animating until relaunch is exactly the kind of thing this setting
    /// exists to prevent.
    static var reduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: - Structure

    /// The notch opening and closing. Enough spring to feel physical, damped
    /// hard enough that it doesn't wobble — the shape is attached to the top of
    /// the screen and overshoot there reads as a glitch rather than as bounce.
    static var panel: Animation {
        reduced ? .easeOut(duration: 0.2)
                : .spring(response: 0.34, dampingFraction: 0.82)
    }

    /// Opening and closing are deliberately *not* the same curve.
    ///
    /// Symmetric animation is the usual default and it's wrong here. Opening is
    /// the moment worth showing, so it gets a longer response and a little
    /// softness. Closing is you having already moved on — a slow exit with any
    /// bounce in it reads as the panel being reluctant to leave, so it's
    /// quicker and critically damped.
    static var panelOpen: Animation {
        reduced ? .easeOut(duration: 0.22)
                : .spring(response: 0.38, dampingFraction: 0.86)
    }

    static var panelClose: Animation {
        reduced ? .easeOut(duration: 0.16)
                : .spring(response: 0.26, dampingFraction: 1.0)
    }

    /// Content arrives *after* the shape has most of its size. Fading it in at
    /// the same instant is what makes an expansion read as a pop: two things
    /// changing at once give the eye nothing to follow.
    static var contentReveal: Animation {
        reduced ? .easeOut(duration: 0.16)
                : .easeOut(duration: 0.2).delay(0.09)
    }

    /// No delay on the way out — content should be gone before the shape
    /// finishes closing, not still visible as the panel shrinks past it.
    static var contentHide: Animation {
        .easeOut(duration: 0.1)
    }

    /// Popups that appear near the pointer: dock previews, the split deck.
    /// Faster than `panel` because they follow the cursor and any lag reads as
    /// the app being slow rather than as the animation being smooth.
    static var popover: Animation {
        reduced ? .easeOut(duration: 0.14)
                : .spring(response: 0.26, dampingFraction: 0.86)
    }

    /// Content changing inside an already-open container — switching tabs,
    /// swapping panes. No spring: the frame isn't moving, so a spring here just
    /// makes text wobble.
    static var content: Animation {
        .easeOut(duration: reduced ? 0.12 : 0.18)
    }

    // MARK: - Feedback

    /// Hover highlights, button presses. Short enough to feel like a direct
    /// response to the pointer.
    static var hover: Animation {
        .easeOut(duration: reduced ? 0.08 : 0.12)
    }

    /// HUDs and transient overlays appearing or leaving.
    static var hud: Animation {
        reduced ? .easeOut(duration: 0.16)
                : .spring(response: 0.3, dampingFraction: 0.8)
    }

    /// Numbers and bars that update continuously — stats, audio levels. Linear
    /// on purpose: an eased curve on a value that changes every tick produces a
    /// visible stutter as each animation restarts mid-flight.
    static var value: Animation {
        .linear(duration: 0.12)
    }

    // MARK: - Transitions

    /// For content swapping inside a fixed frame.
    static var contentSwap: AnyTransition {
        reduced
            ? .opacity
            : .asymmetric(insertion: .opacity.combined(with: .offset(y: 4)),
                          removal: .opacity)
    }

    /// The expanded pane appearing. It starts slightly high and slightly
    /// small, so it reads as unfolding downwards out of the notch rather than
    /// being switched on in place.
    static var panelContent: AnyTransition {
        reduced
            ? .opacity
            : .opacity
                .combined(with: .offset(y: -8))
                .combined(with: .scale(scale: 0.97, anchor: .top))
    }

    /// For popups that grow out of a point.
    static var popIn: AnyTransition {
        reduced
            ? .opacity
            : .scale(scale: 0.96, anchor: .center).combined(with: .opacity)
    }
}
