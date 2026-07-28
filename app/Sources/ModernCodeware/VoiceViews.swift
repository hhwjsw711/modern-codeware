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
    var bars = 9

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<bars, id: \.self) { i in
                Capsule()
                    .fill(tint)
                    .frame(width: 3.5, height: height(for: i))
            }
        }
        .frame(height: 26)
        // Springs, not linear: the bars are reacting to your voice, and a
        // critically damped settle reads as responsive rather than mechanical.
        .animation(.spring(duration: 0.16, bounce: 0), value: samples.last)
    }

    /// Outer bars read slightly older audio, so energy appears to travel outward
    /// from the middle. Nine discrete capsules rather than one sampled path — at
    /// 48 bars the strokes merged into a solid lens shape.
    private func height(for i: Int) -> CGFloat {
        guard !samples.isEmpty else { return 3 }
        let centre = Double(bars - 1) / 2
        let distance = abs(Double(i) - centre)
        let lag = Int(distance * 3)
        let value = Double(samples[max(0, samples.count - 1 - lag)])
        let falloff = 1 - (distance / max(centre, 1)) * 0.45
        return max(3, value * 23 * falloff)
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
                        Text("Listening").optical(19, .medium)
                            .foregroundStyle(.secondary)
                            .frame(width: 420, alignment: .leading)
                    } else {
                        Text(liveText).optical(19, .medium).lineLimit(2)
                            .frame(width: 420, alignment: .leading)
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
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .fixedSize()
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
    let transcribing: Bool
    let draft: String

    private var arming: Double { min(1, Double(pressure) / 0.5) }
    private var visible: Bool { mode == .dictate || transcribing || !draft.isEmpty }

    var body: some View {
        Group {
            if visible {
                HStack(spacing: 16) {
                    Image(systemName: "rt.rectangle.roundedtop").optical(20)
                        .foregroundStyle(mode == .dictate ? .red : .secondary)

                    if mode == .dictate {
                        Text("Dictating").optical(17, .medium).foregroundStyle(.red)
                        Spacer(minLength: 12)
                        Waveform(samples: waveform, tint: .red)
                    } else if transcribing {
                        // No partials from the hosted endpoint, so this is the
                        // honest state rather than a stalled empty transcript.
                        Text("Transcribing…").optical(17, .medium).foregroundStyle(.blue)
                        Spacer()
                        ProgressView().controlSize(.small)
                    } else if !liveText.isEmpty {
                        Text(liveText).optical(18, .medium).lineLimit(2)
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
