import AppKit

/// Describes where the hardware notch (or the fallback pill) lives and how large the
/// island is in each visual state. All screen-space rects use AppKit's global
/// coordinate system (origin bottom-left).
struct NotchGeometry: Equatable {
    struct CornerRadii: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }

    /// Used on external displays and Macs without a notch.
    static let fallbackSize = CGSize(width: 180, height: 32)
    /// Content area shown below the notch band when expanded.
    static let expandedContentSize = CGSize(width: 380, height: 160)
    /// Width added on each side of the notch while peeking.
    static let peekWingWidth: CGFloat = 72
    /// Extra room around the expanded island so spring overshoot is never clipped.
    static let overshootMargin: CGFloat = 24
    /// How close (in points) a file drag must get to the notch to open the island.
    static let dragActivationPadding: CGFloat = 120

    let screenFrame: CGRect
    let notchSize: CGSize
    let hasNotch: Bool

    /// Prefers the display that physically has a notch (the built-in panel), falling back
    /// to `NSScreen.main` so the island also works on external or notch-less displays.
    @MainActor
    static func detect() -> NotchGeometry {
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = notched ?? NSScreen.main ?? NSScreen.screens.first else {
            return NotchGeometry(screenFrame: .zero, notchSize: fallbackSize, hasNotch: false)
        }

        let topInset = screen.safeAreaInsets.top
        if topInset > 0,
           let leftArea = screen.auxiliaryTopLeftArea,
           let rightArea = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - leftArea.width - rightArea.width
            if width > 0 {
                return NotchGeometry(
                    screenFrame: screen.frame,
                    notchSize: CGSize(width: width.rounded(), height: topInset),
                    hasNotch: true
                )
            }
        }

        return NotchGeometry(screenFrame: screen.frame, notchSize: fallbackSize, hasNotch: false)
    }

    func cornerRadii(for state: NotchState) -> CornerRadii {
        switch state {
        case .idle: return CornerRadii(top: 0, bottom: hasNotch ? 8 : 10)
        case .peek: return CornerRadii(top: 6, bottom: 12)
        case .expanded: return CornerRadii(top: 10, bottom: 24)
        }
    }

    /// Size of the island body, excluding the small outward "ears" at the top corners.
    func bodySize(for state: NotchState) -> CGSize {
        switch state {
        case .idle:
            return notchSize
        case .peek:
            return CGSize(width: notchSize.width + 2 * Self.peekWingWidth, height: notchSize.height)
        case .expanded:
            return CGSize(
                width: max(Self.expandedContentSize.width, notchSize.width + 2 * Self.peekWingWidth),
                height: notchSize.height + Self.expandedContentSize.height
            )
        }
    }

    /// Full drawn size of the island, including the top-corner ears.
    func frameSize(for state: NotchState) -> CGSize {
        let body = bodySize(for: state)
        let radii = cornerRadii(for: state)
        return CGSize(width: body.width + 2 * radii.top, height: body.height)
    }

    /// The island's visible rect in global screen coordinates.
    func islandScreenRect(for state: NotchState) -> CGRect {
        let size = frameSize(for: state)
        return CGRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// The fixed panel frame: large enough for the expanded island plus overshoot room,
    /// pinned to the top-center of the screen.
    var panelFrame: CGRect {
        let expanded = frameSize(for: .expanded)
        let width = expanded.width + 2 * Self.overshootMargin
        let height = expanded.height + Self.overshootMargin
        return CGRect(
            x: screenFrame.midX - width / 2,
            y: screenFrame.maxY - height,
            width: width,
            height: height
        )
    }

    /// Zone around the notch that opens the island while files are being dragged.
    var dragActivationRect: CGRect {
        islandScreenRect(for: .idle).insetBy(
            dx: -Self.dragActivationPadding,
            dy: -Self.dragActivationPadding
        )
    }
}
