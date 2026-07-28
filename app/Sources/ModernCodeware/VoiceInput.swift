import AVFoundation
import AppKit
import Observation

/// Width of the rolling waveform window. File-scope rather than a static member:
/// referencing `Self` in a stored-property initializer trips the @Observable macro.
let waveformSampleCount = 96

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
    /// Smoothed 0…1 microphone level.
    var level: Float = 0
    /// Rolling amplitude history — the newest sample is last. Drawn as a
    /// mirrored waveform so it reads as the shape of what you actually said,
    /// rather than a row of bars that only shows the current instant.
    var waveform: [Float] = Array(repeating: 0, count: waveformSampleCount)
    var micDenied = false

    private let engine = AVAudioEngine()
    private var running = false
    private let meter = LevelBox()
    private var pump: Timer?
    private var capture: AVAudioFile?

    /// Where held-trigger audio lands. Engine-agnostic on purpose: whichever STT
    /// we settle on has to be judged on real utterances with real vocabulary, and
    /// a leaderboard cannot tell us how any of them handle "noah/backfill-c-curation".
    nonisolated static func samplesDirectory() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "modern-codeware/samples")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Most recent capture, for benching.
    var lastCapture: URL?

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
        guard format.channelCount > 0, format.sampleRate > 0 else { return }

        // Tap installation is deliberately delegated to a `nonisolated` helper.
        //
        // A closure written inside a @MainActor context INHERITS that isolation,
        // regardless of what it captures — and `installTap`'s block is not
        // @Sendable, so nothing prevents the inference. Calling it from the
        // realtime audio thread then trips Swift's isolation assertion and traps
        // (EXC_BREAKPOINT in _swift_task_checkIsolatedSwift). Removing `self`
        // from the capture list does not help; the closure's own isolation is
        // the problem.
        // Also capture to disk. Same tap, so the recording is exactly the audio
        // the meter reacted to — no second mic client, no drift.
        capture = Self.makeCaptureFile(format: format)
        lastCapture = capture?.url

        Self.installMeterTap(on: input, format: format, box: meter, file: capture)

        do { try engine.start() } catch { capture = nil; return }
        running = true

        let box = meter

        // Pull at display-ish rate rather than pushing a Task per audio buffer
        // (~47/sec, all of them coalescing into one visible frame anyway).
        pump = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let v = box.read()
                self.level = v
                self.waveform.removeFirst()
                self.waveform.append(v)
            }
        }
    }

    func stopMetering() {
        pump?.invalidate()
        pump = nil
        guard running else { level = 0; return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        level = 0
        waveform = Array(repeating: 0, count: waveformSampleCount)
        meter.reset()
        capture = nil   // closes on deinit, flushing the header
    }
}

extension VoiceInput {
    /// nonisolated so the tap closure is NOT inferred as @MainActor. This is the
    /// whole reason this function exists.
    nonisolated private static func makeCaptureFile(format: AVAudioFormat) -> AVAudioFile? {
        // Timestamped by wall clock so a bench run reads in order.
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        let name = stamp.string(from: Date())
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        let url = samplesDirectory().appending(path: "utterance-\(name).wav")
        return try? AVAudioFile(forWriting: url, settings: format.settings)
    }

    nonisolated private static func installMeterTap(on input: AVAudioInputNode,
                                                    format: AVAudioFormat,
                                                    box: LevelBox,
                                                    file: AVAudioFile?) {
        input.removeTap(onBus: 0)   // idempotent; installing twice on a bus traps
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            // Single writer from the tap thread, which is what AVAudioFile wants.
            try? file?.write(from: buffer)

            guard let channel = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }

            var sum: Float = 0
            for i in 0..<n { sum += channel[i] * channel[i] }
            let rms = (sum / Float(n)).squareRoot()

            // dBFS → 0…1 across a 50 dB window, roughly the useful range of a
            // voice at conversational distance.
            let db = 20 * log10(max(rms, 1e-7))
            box.write(max(0, min(1, (db + 50) / 50)))
        }
    }
}

/// Hand-off between the realtime audio thread and the main actor.
///
/// Deliberately outside any actor: the audio tap must not touch isolated state.
/// Smoothing lives here so it happens at audio rate — fast attack so the meter
/// snaps up with your voice, slow release so it falls back instead of strobing
/// on every syllable.
private final class LevelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Float = 0

    func write(_ incoming: Float) {
        lock.lock()
        let smoothing: Float = incoming > value ? 0.5 : 0.12
        value += (incoming - value) * smoothing
        lock.unlock()
    }

    func read() -> Float {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func reset() { lock.lock(); value = 0; lock.unlock() }
}
