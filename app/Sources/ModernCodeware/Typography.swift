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
    func thickChrome(corner: CGFloat, dim: Double = 0.42) -> some View {
        modifier(ThickChrome(corner: corner, dim: dim))
    }
}

/// A heavier tier of the same material.
///
/// apple-design §12: bigger surfaces should read as thicker — stronger blur and a
/// deeper shadow than small chips. The voice overlay was using the same `.regular`
/// glass as the top-bar chips despite being large and carrying long text, which is
/// exactly where legibility over busy content collapses.
///
/// A dark scrim sits *under* the glass rather than over it, so text contrast is
/// guaranteed regardless of what is behind — §12 also says never stack a light
/// translucent surface on another, and this stacks dark-under-light, not light-on-light.
private struct ThickChrome: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let corner: CGFloat
    /// How much dark to put under the glass. 0.42 for cards carrying long text over anything, which
    /// is what this tier was built for. The big summoned surfaces — the dial, the history — pass
    /// less: they are up for a couple of seconds over your own work, and at full strength they read
    /// as a black hole punched in the screen rather than as glass lying on top of it.
    var dim: Double = 0.42

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    RoundedRectangle(cornerRadius: corner)
                        .fill(Color(nsColor: .windowBackgroundColor))
                } else {
                    RoundedRectangle(cornerRadius: corner)
                        .fill(.black.opacity(dim))
                }
            }
            .modifier(GlassIfAvailable(corner: corner, disabled: reduceTransparency))
            .overlay {
                // Defined edge: the bright top rim reads as light catching the
                // material, and gives the panel a boundary over busy content.
                RoundedRectangle(cornerRadius: corner)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.55), radius: 34, y: 16)
    }
}

private struct GlassIfAvailable: ViewModifier {
    let corner: CGFloat
    let disabled: Bool
    func body(content: Content) -> some View {
        if disabled { content }
        else { content.glassEffect(.regular, in: .rect(cornerRadius: corner)) }
    }
}

/// Apple ships damping 1.0 / response 0.4 for a reposition, and reserves bounce
/// for motion the user's own gesture gave momentum to. A D-pad press carries no
/// momentum, so focus movement is critically damped — overshoot on a discrete
/// button press reads as sloppiness rather than physicality.
extension Animation {
    static let focusMove = Animation.spring(duration: 0.4, bounce: 0)
    static let focusScale = Animation.spring(duration: 0.32, bounce: 0)
    /// Floating cards arriving and leaving: the voice overlay, the app picker.
    /// Critically damped for the same reason as focus movement — a bumper or trigger
    /// press carries no momentum to overshoot with.
    static let cardArrival = Animation.spring(duration: 0.28, bounce: 0)
}

/// Claude's brand coral (#D97757). The colour of anything that is the agent speaking or
/// working — its icon and its outline — so "this is the AI" reads as one identity across the
/// note capsule, the answer card, and the live run. Replaces the earlier purple, which was
/// arbitrary and belonged to nothing.
extension Color {
    static let claude = Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255)
}

/// One arrival for every floating card, so they cannot drift apart. The scale is
/// deliberately shallow: a card that grows from far away reads as a notification
/// demanding attention, and these are answers to something you just did.
extension AnyTransition {
    /// @MainActor because AnyTransition is not Sendable; a static let would otherwise be
    /// shared mutable state. Views are main-actor anyway, so this costs nothing.
    @MainActor static let card = AnyTransition.opacity.combined(with: .scale(scale: 0.97))
    /// The capture thumbnail, which enters and leaves through the edge it sits against. The
    /// system's own screenshot preview moves this way, and the direction is the point: it reads
    /// as the shot being set down over there, rather than as a card demanding to be read.
    @MainActor static let shot = AnyTransition.move(edge: .trailing).combined(with: .opacity)
}
