import SwiftUI

struct RadialMenuView: View {
    @ObservedObject var controller: RadialMenuController

    private var items: [RadialMenuController.Item] { RadialMenuController.Item.allCases }

    var body: some View {
        GeometryReader { geometry in
            let centre = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let radius = controller.wheelRadius

            ZStack {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    wedge(index: index, item: item, centre: centre, radius: radius)
                }

                hub(centre: centre)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .opacity(controller.isVisible ? 1 : 0)
        .scaleEffect(controller.isVisible ? 1 : 0.86)
        .animation(Motion.popover, value: controller.isVisible)
    }

    // MARK: - Wedge

    private func wedge(index: Int,
                       item: RadialMenuController.Item,
                       centre: CGPoint,
                       radius: CGFloat) -> some View {
        let selected = controller.selection == item
        let step = 2 * Double.pi / Double(items.count)

        // Wedge 0 points straight up, running clockwise — matching how the
        // controller maps the pointer angle.
        let angle = Double(index) * step
        let offsetX = sin(angle) * Double(radius * 0.72)
        let offsetY = -cos(angle) * Double(radius * 0.72)

        return VStack(spacing: 3) {
            Image(systemName: item.symbol)
                .font(.system(size: selected ? 16 : 14, weight: .medium))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.85))

            Text(item.title)
                .font(.system(size: 9, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.6))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 74, height: 54)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.white : Color.black.opacity(0.78))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(selected ? 0 : 0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        )
        .scaleEffect(selected ? 1.12 : 1)
        .position(x: centre.x + CGFloat(offsetX), y: centre.y + CGFloat(offsetY))
        .animation(Motion.popover, value: selected)
    }

    // MARK: - Hub

    private func hub(centre: CGPoint) -> some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.8))
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .frame(width: 44, height: 44)

            if let selection = controller.selection {
                Image(systemName: selection.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                // Nothing chosen yet: releasing here cancels, so say so.
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .position(centre)
        .animation(Motion.hover, value: controller.selection)
    }
}
