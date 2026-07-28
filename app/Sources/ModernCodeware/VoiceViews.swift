import SwiftUI

/// Live microphone level. Real audio, not a decorative pulse — the whole point
/// is proving the mic is responding to *your* voice, which a timed animation
/// cannot do (apple-design §13: feedback must be caused by the actual event).
struct LevelMeter: View {
    let level: Float
    let tint: Color
    var bars = 18

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<bars, id: \.self) { i in
                // Slight arch so the middle reads as the centre of the voice.
                let arch = 1 - abs(Double(i) - Double(bars - 1) / 2) / Double(bars)
                let lit = Double(level) * (0.55 + arch * 0.9)
                Capsule()
                    .fill(tint)
                    .frame(width: 3, height: max(3, lit * 26))
                    .opacity(0.35 + lit * 0.65)
            }
        }
        .frame(height: 26)
        .animation(.linear(duration: 0.05), value: level)
    }
}

/// LT — command speech. Centred like Spotlight, because it acts on the whole
/// app rather than on one field (§16 grouping & mapping).
struct CommandOverlay: View {
    let mode: VoiceMode
    let pressure: Float
    let level: Float

    private var arming: Double { min(1, Double(pressure) / 0.5) }

    var body: some View {
        Group {
            switch mode {
            case .command:
                capsule {
                    Image(systemName: "lt.rectangle.roundedtop").optical(22)
                    Text("Listening").optical(19, .medium)
                    LevelMeter(level: level, tint: .green)
                }
            case .parsed(let intent):
                capsule {
                    Image(systemName: "arrow.right").optical(18, .semibold)
                    Text(intent).optical(19, .medium)
                }
            default:
                EmptyView()
            }
        }
        // Pressure drives the visual 1:1 while engagement stays a threshold —
        // fluid without making "am I recording?" ambiguous.
        .scaleEffect(0.94 + 0.06 * arming)
        .opacity(mode == .idle ? 0 : 0.35 + 0.65 * arming)
        .animation(.spring(duration: 0.28, bounce: 0), value: mode)
    }

    private func capsule<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 14, content: content)
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .chromeSurface(corner: 26)
            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
    }
}

/// RT — dictation. Docked at the destination rather than centred, because it
/// fills a specific thing. Same glyph language and meter as the command
/// overlay so they read as siblings, different position so they never blur.
struct DictateBar: View {
    let mode: VoiceMode
    let pressure: Float
    let level: Float
    let draft: String

    private var arming: Double { min(1, Double(pressure) / 0.5) }
    private var visible: Bool { mode == .dictate || !draft.isEmpty }

    var body: some View {
        Group {
            if visible {
                HStack(spacing: 16) {
                    Image(systemName: "rt.rectangle.roundedtop").optical(20)
                        .foregroundStyle(mode == .dictate ? .red : .secondary)

                    if mode == .dictate {
                        Text("Dictating").optical(17, .medium).foregroundStyle(.red)
                        LevelMeter(level: level, tint: .red)
                        Spacer()
                    } else {
                        // Never auto-sent (D10): you always see what it heard.
                        Text(draft).optical(18, .medium).lineLimit(2)
                        Spacer()
                        HStack(spacing: 14) {
                            Label("Send", systemImage: "a.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.black.opacity(0.82), .green)
                            Label("Discard", systemImage: "b.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.black.opacity(0.82), .red)
                        }
                        .optical(15, .medium)
                        .labelStyle(.titleAndIcon)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 15)
                .chromeSurface(corner: 20)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                .opacity(mode == .dictate ? 0.4 + 0.6 * arming : 1)
                .scaleEffect(y: mode == .dictate ? 0.96 + 0.04 * arming : 1, anchor: .bottom)
            }
        }
        .animation(.spring(duration: 0.28, bounce: 0), value: mode)
        .animation(.spring(duration: 0.28, bounce: 0), value: draft)
    }
}
