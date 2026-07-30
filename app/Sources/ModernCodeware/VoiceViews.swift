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

/// One overlay for every voice state, centred, at a fixed width.
///
/// Command and dictate were originally two surfaces in two places — the idea being
/// that position would distinguish them, since pressing the wrong trigger is the
/// main failure mode. Collapsed to one because the distinction stopped earning its
/// keep: with no live partials there is nothing to show *at the destination*, so a
/// second location was two places to look instead of one.
///
/// Width is fixed so the capsule does not resize as text arrives. It jumping around
/// mid-utterance was worse than the wasted space.
struct VoiceOverlay: View {
    let mode: VoiceMode
    let pressure: Float
    let waveform: [Float]
    let transcript: String
    let transcribing: Bool
    /// A command is being classified/dispatched. The transcript stays up so you can read
    /// what was heard, but the Copy/Clear actions do not — a command is not a draft you
    /// confirm, and flashing them for the ~200ms of routing then wiping read as a glitch.
    let routing: Bool
    /// Supplied rather than derived: the model owns the mapping from what Ⓐ and Ⓑ do
    /// to what they are called, so the two cannot disagree.
    let confirmTitle: String
    let dismissTitle: String
    /// Rewrite-in-my-voice state. Shown because arming it is invisible otherwise, and an
    /// unmarked filter that rewrites what you say is exactly the kind of thing you must be able to
    /// see is on before you speak.
    var styleArmed = false
    var restyling = false
    var styleFailed = false
    let scroll: CGFloat
    let onExtent: (CGFloat) -> Void

    private var arming: Double { min(1, Double(pressure) / 0.5) }

    private var visible: Bool {
        mode != .idle || transcribing || !transcript.isEmpty
    }

    /// Only the settled transcript is actionable.
    private var showsActions: Bool {
        mode == .idle && !transcribing && !transcript.isEmpty && !routing
    }

    var body: some View {
        // ZStack, not Group. Group is a transparent passthrough with no layout of its
        // own, so the `if` collapsed into whatever VStack contained the overlay and the
        // `.animation` below had no stable container to animate a removal within — the
        // card appeared instantly and vanished on the frame. A real container gives the
        // transition something that persists across the identity change.
        ZStack {
            if visible {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        glyph
                        content
                    }
                    // While LT is held the D-pad tiles the app in front. Said here, on the
                    // card that only appears during the hold, because out in free mode
                    // there is no menu bar to discover it from.
                    if mode == .command {
                        HStack(spacing: 16) {
                            tileHint("arrow.left.to.line", "half")
                            tileHint("arrow.right.to.line", "half")
                            tileHint("arrow.up.to.line", "fill")
                            Text("d-pad").optical(12).foregroundStyle(.tertiary)
                        }
                    }
                    if showsActions {
                        HStack(spacing: 14) {
                            Spacer()
                            action("a.circle.fill", .green, confirmTitle)
                            action("b.circle.fill", .red, dismissTitle)
                        }
                    }
                }
                .frame(width: 620, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .thickChrome(corner: 26)
                // Pressure drives the visual 1:1 while engagement stays a
                // threshold — fluid without making "am I recording?" ambiguous.
                .scaleEffect(0.96 + 0.04 * (mode == .idle ? 1 : arming))
                .opacity(mode == .idle ? 1 : 0.45 + 0.55 * arming)
                // Explicit, because `.animation(value:)` alone animates property
                // changes but not the insertion and removal of the view itself —
                // which is why Ⓐ and Ⓑ made the whole card vanish on the frame.
                .transition(.card)
            }
        }
        // Sized to the card even while empty, so its arrival and departure do not
        // reflow the column around it.
        .frame(width: 620 + 48)
        .animation(.cardArrival, value: visible)
        .animation(.cardArrival, value: transcribing)
    }

    /// Symbol and text styled separately. Applying palette `foregroundStyle` to a
    /// whole `Label` also paints its text with the first colour — which is how the
    /// captions came out black on dark glass.
    private func tileHint(_ symbol: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).optical(12, .semibold).foregroundStyle(.secondary)
            Text(label).optical(12).foregroundStyle(.tertiary)
        }
    }

    private func action(_ symbol: String, _ tint: Color, _ title: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black.opacity(0.82), tint)
                .optical(19)
            Text(title)
                .optical(14, .medium)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var glyph: some View {
        switch mode {
        case .command:
            Image(systemName: "lt.rectangle.roundedtop").optical(21).foregroundStyle(.green)
        case .dictate:
            Image(systemName: "rt.rectangle.roundedtop").optical(21).foregroundStyle(.red)
        case .parsed:
            Image(systemName: "arrow.right").optical(19, .semibold).foregroundStyle(.green)
        case .idle:
            Image(systemName: "waveform").optical(20).foregroundStyle(.blue)
        }
    }

    private func styleBadge(_ text: String, _ tint: Color) -> some View {
        Text(text)
            .optical(12, .bold).tracking(0.4)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(tint.opacity(0.22), in: .capsule)
            .overlay { Capsule().stroke(tint.opacity(0.5), lineWidth: 1) }
            .foregroundStyle(tint)
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .command:
            Text("Listening").optical(19, .medium).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Waveform(samples: waveform, tint: .green)

        case .dictate:
            HStack(spacing: 9) {
                Text("Dictating").optical(19, .medium).foregroundStyle(.secondary)
                if styleArmed { styleBadge("in ur voice", .orange) }
            }
            Spacer(minLength: 12)
            Waveform(samples: waveform, tint: .red)

        case .parsed(let intent):
            Text(intent).optical(19, .medium)
            Spacer(minLength: 0)

        case .idle:
            if restyling {
                // Its own state rather than folding into "Transcribing…": the words are already
                // heard and a second wait with no explanation reads as a stall.
                HStack(spacing: 9) {
                    Text("Restyling…").optical(19, .medium).foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
            } else if transcribing {
                // No partials from the hosted endpoint, so this is the honest
                // state rather than an empty transcript that reads as stalled.
                Text("Transcribing…").optical(19, .medium).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                ProgressView().controlSize(.small)
            } else if routing {
                // Heard it, deciding what it is. Keeps the transcript readable and adds a
                // spinner so the moment before it acts does not look like a freeze.
                Text(transcript).optical(19, .medium)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 12)
                ProgressView().controlSize(.small)
            } else {
                // A failed rewrite says so, next to the text it failed to rewrite. The original
                // stands — throwing away what someone just dictated because a model call fell over
                // would be indefensible — but leaving it unmarked would let a plain transcript pass
                // for a styled one, which is the silent-no-op failure this project keeps relearning.
                if styleFailed {
                    styleBadge("restyle failed — ur words, unchanged", .orange)
                }
                // Whole transcript, never truncated: this is the text about to be
                // sent, so a hidden tail is exactly the thing you need to catch.
                // Scrolls past the cap rather than growing without bound.
                StickScroll(offset: scroll, height: 260, sizesToContent: true, extent: onExtent) {
                    Text(transcript)
                        .optical(19, .medium)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
