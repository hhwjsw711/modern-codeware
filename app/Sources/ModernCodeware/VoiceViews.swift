import SwiftUI

/// Live scrolling waveform. Real audio, not a decorative pulse — the point is
/// proving the mic is responding to *your* voice, which a timed animation cannot
/// do (apple-design §13: feedback must be caused by the actual event).
///
/// Mirrored around the centre line and scrolling right-to-left, so it shows the
/// shape of the whole utterance rather than only the current instant. Drawn in a
/// Canvas: one path, no per-bar view, so 96 samples at 30Hz stays cheap.
struct Waveform: View {
    let samples: [Float]
    let tint: Color

    var body: some View {
        Canvas { ctx, size in
            guard samples.count > 1 else { return }
            let step = size.width / CGFloat(samples.count - 1)
            let mid = size.height / 2
            var path = Path()
            for (i, s) in samples.enumerated() {
                let x = CGFloat(i) * step
                // Fade older samples so the newest edge reads as "now".
                let recency = CGFloat(i) / CGFloat(samples.count - 1)
                let h = max(1, CGFloat(s) * mid * (0.35 + 0.65 * recency))
                path.move(to: CGPoint(x: x, y: mid - h))
                path.addLine(to: CGPoint(x: x, y: mid + h))
            }
            ctx.stroke(path, with: .color(tint), style: .init(lineWidth: 2, lineCap: .round))
        }
        .frame(height: 30)
        .animation(.linear(duration: 1.0 / 30), value: samples.last)
    }
}

/// LT — command speech. Centred like Spotlight, because it acts on the whole
/// app rather than on one field (§16 grouping & mapping).
struct CommandOverlay: View {
    let mode: VoiceMode
    let pressure: Float
    let waveform: [Float]
    let liveText: String

    private var arming: Double { min(1, Double(pressure) / 0.5) }

    var body: some View {
        Group {
            switch mode {
            case .command:
                capsule {
                    Image(systemName: "lt.rectangle.roundedtop").optical(22)
                    // Live text once there is any, otherwise the prompt. The
                    // waveform stays either way — it is the proof the mic is hot.
                    if liveText.isEmpty {
                        Text("Listening").optical(19, .medium).foregroundStyle(.secondary)
                    } else {
                        Text(liveText).optical(20, .medium).lineLimit(2)
                            .frame(maxWidth: 620, alignment: .leading)
                    }
                    Waveform(samples: waveform, tint: .green)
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
    let waveform: [Float]
    let liveText: String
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
                        if liveText.isEmpty {
                            Text("Dictating").optical(17, .medium).foregroundStyle(.red)
                        } else {
                            Text(liveText).optical(19, .medium).lineLimit(2)
                        }
                        Spacer(minLength: 12)
                        Waveform(samples: waveform, tint: .red)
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
