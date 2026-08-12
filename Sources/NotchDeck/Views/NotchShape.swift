import SwiftUI

/// The notch silhouette: two concave flares at the top that blend into the
/// menu bar, straight sides, and rounded bottom corners.
///
/// The passed-in rect includes the flares, so the "body" is
/// `rect.width - 2 * topFlare` wide.
struct NotchShape: Shape {
    var topFlare: CGFloat = Layout.flare
    var bottomRadius: CGFloat = Layout.bottomRadius

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topFlare, bottomRadius) }
        set {
            topFlare = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let flare = max(0, min(topFlare, rect.width / 2))
        let bottom = max(0, min(bottomRadius, min(rect.height, (rect.width - flare * 2) / 2)))

        var path = Path()

        // Top-left, flaring outwards into the menu bar.
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + flare, y: rect.minY + flare),
            control: CGPoint(x: rect.minX + flare, y: rect.minY)
        )

        // Left edge down to the bottom-left corner.
        path.addLine(to: CGPoint(x: rect.minX + flare, y: rect.maxY - bottom))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + flare + bottom, y: rect.maxY),
            control: CGPoint(x: rect.minX + flare, y: rect.maxY)
        )

        // Bottom edge.
        path.addLine(to: CGPoint(x: rect.maxX - flare - bottom, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - flare, y: rect.maxY - bottom),
            control: CGPoint(x: rect.maxX - flare, y: rect.maxY)
        )

        // Right edge back up, then the top-right flare.
        path.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.minY + flare))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - flare, y: rect.minY)
        )

        path.closeSubpath()
        return path
    }
}
