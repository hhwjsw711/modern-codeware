import AVFoundation
import AppKit
import Observation

/// Push-to-talk plumbing: Wispr Flow drives transcription, we drive the level
/// meter and the state machine around it.
///
/// Flow owns "audio is live" — it draws its own overlay and we cannot suppress
/// it. Our indicators say which MODE you are in and what happens on release,
/// which is information Flow does not have.
///
/// The meter taps the mic ourselves rather than faking a pulse: a pulse that
/// animates whether or not audio arrives is exactly the non-causal feedback
/// apple-design §13 warns against. macOS permits concurrent input clients, so
/// this coexists with Flow's own capture.
@Observable
@MainActor
final class VoiceInput {
    /// Smoothed 0…1 microphone level for the meter.
    var level: Float = 0
    var micDenied = false

    private let engine = AVAudioEngine()
    private var running = false

    // MARK: Wispr Flow

    /// Undocumented but stable: the same routes a public Raycast extension uses.
    /// Verified working via `open -b com.electron.wispr-flow`.
    private enum Flow {
        static func send(_ route: String) {
            guard let url = URL(string: "wispr-flow://\(route)") else { return }
            NSWorkspace.shared.open(url)
        }
        static func start() { send("start-hands-free") }
        static func stop() { send("stop-hands-free") }
    }

    func beginDictation() { Flow.start(); startMetering() }
    func endDictation() { Flow.stop(); stopMetering() }

    // MARK: Metering

    func requestMicAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: micDenied = false
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in self.micDenied = !granted }
            }
        default: micDenied = true
        }
    }

    func startMetering() {
        guard !running, !micDenied else { return }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.channelCount > 0 else { return }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }

            var sum: Float = 0
            for i in 0..<n { sum += channel[i] * channel[i] }
            let rms = (sum / Float(n)).squareRoot()

            // dBFS → 0…1 across a 50 dB window, which is roughly the useful
            // range of a voice at conversational distance.
            let db = 20 * log10(max(rms, 1e-7))
            let norm = max(0, min(1, (db + 50) / 50))

            Task { @MainActor in
                // Fast attack, slow release: the meter should snap up with your
                // voice and fall back gently, not strobe on every syllable.
                let smoothing: Float = norm > self?.level ?? 0 ? 0.5 : 0.12
                self?.level += ((norm) - (self?.level ?? 0)) * smoothing
            }
        }
        do { try engine.start(); running = true } catch { running = false }
    }

    func stopMetering() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        level = 0
    }
}
