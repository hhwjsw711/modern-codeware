import SwiftUI

/// Optical tracking, per *The Details of UI Typography* (WWDC 2020): tracking is
/// **size-specific**. Large text reads too loose as it scales up and wants
/// negative tracking; small text wants a slight positive bump for legibility.
/// A single fixed letter-spacing is therefore wrong somewhere in any type scale.
enum Optical {
    static func tracking(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<12:  0.3     // tiny labels open up
        case ..<15:  0.15
        case ..<22:  0       // body sits at neutral
        case ..<30: -0.4     // headings tighten
        default:    -0.8     // display tightens hard
        }
    }
}

extension View {
    /// Font and its matching optical tracking in one call, so the two cannot drift.
    func optical(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight))
            .tracking(Optical.tracking(size))
    }
}

/// Chrome surface. Liquid Glass normally, solid when the user has asked for
/// reduced transparency — §14 says translucency is a preference, not a given.
private struct ChromeSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let corner: CGFloat

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(nsColor: .controlBackgroundColor),
                            in: .rect(cornerRadius: corner))
                .overlay {
                    RoundedRectangle(cornerRadius: corner).stroke(.separator, lineWidth: 1)
                }
        } else {
            content.glassEffect(.regular, in: .rect(cornerRadius: corner))
        }
    }
}

extension View {
    func chromeSurface(corner: CGFloat) -> some View { modifier(ChromeSurface(corner: corner)) }
}

/// Apple ships damping 1.0 / response 0.4 for a reposition, and reserves bounce
/// for motion the user's own gesture gave momentum to. A D-pad press carries no
/// momentum, so focus movement is critically damped — overshoot on a discrete
/// button press reads as sloppiness rather than physicality.
extension Animation {
    static let focusMove = Animation.spring(duration: 0.4, bounce: 0)
    static let focusScale = Animation.spring(duration: 0.32, bounce: 0)
}
