import AVFoundation
import AppKit
import Observation

/// Width of the rolling waveform window. File-scope rather than a static member:
/// referencing `Self` in a stored-property initializer trips the @Observable macro.
let waveformSampleCount = 96

/// Push-to-talk transcription, entirely on-device.
///
/// Owns the microphone: level, waveform, capture to disk, and handing samples to
/// Parakeet. Transcription itself lives in `Parakeet`.
///
/// Went via Wispr Flow, then Apple's SpeechTranscriber, now Parakeet. Flow pasted
/// into whatever field had focus; Apple's module streams well but its vocabulary
/// biasing is a documented no-op, so it could not learn the identifiers this app
/// is mostly about.
///
/// The surface here is deliberately narrow — `beginDictation`, `endDictation`,
/// `waveform`, `liveText` — so swapping the engine later touches only this file.
@Observable
@MainActor
final class VoiceInput {
    /// Smoothed 0…1 microphone level.
    var level: Float = 0
    /// Rolling amplitude history, newest last. Mirrored into a waveform so it
    /// shows the shape of the utterance, not only the current instant.
    var waveform: [Float] = Array(repeating: 0, count: waveformSampleCount)

    /// Transcript as it arrives. Volatile segments are replaced in place, so this
    /// updates mid-utterance rather than only at the end.
    var liveText: String = ""
    var micDenied = false
    var engineNote: String?
    var lastCapture: URL?

    /// Called with the finished transcript. The Bool says whether the hold was LT
    /// (a command to route) or RT (a draft to confirm).
    var onTranscript: ((String, Bool) -> Void)?
    private var holdWasCommand = false

    private let engine = AVAudioEngine()
    private var running = false
    private let meter = LevelBox()
    private var pump: Timer?
    private var capture: AVAudioFile?

    var asrState: FalASR.State = .idle
    var hasKey = true

    private let asr = FalASR()
    private let queue = SampleQueue()
    /// Upload at 16kHz mono — a 14.7s clip goes from 1.4MB to 474KB, and the
    /// model resamples to this anyway.
    private let uploadRate: Double = 16_000
    /// The whole utterance, accumulated so it can be written as one file.
    private var utterance: [Float] = []

    /// Where held-trigger audio lands, for benching engines against real
    /// utterances with real vocabulary. No leaderboard can say how any of them
    /// handles "noah/backfill-c-curation".
    nonisolated static func samplesDirectory() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "modern-codeware/samples")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Setup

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

    func prepare() async {
        hasKey = await asr.hasKey
        if !hasKey {
            engineNote = "no fal key — see ~/.config/modern-codeware/fal-key"
        }
    }

    // MARK: Dictation

    func beginDictation(isCommand: Bool = false) {
        guard !micDenied, hasKey else { return }
        holdWasCommand = isCommand
        liveText = ""
        engineNote = nil
        asrState = .idle
        utterance.removeAll(keepingCapacity: true)
        queue.reset()
        startMetering()
    }

    func endDictation() {
        stopMetering()
        // Whatever the pump had not drained still belongs to this utterance.
        utterance.append(contentsOf: queue.drain())
        let samples = utterance
        utterance.removeAll(keepingCapacity: true)

        Diag.log("hold ended: \(samples.count) samples (\(String(format: "%.2f", Double(samples.count)/uploadRate))s)")
        guard samples.count > 4_800 else {   // < 0.3s is a stray press
            Diag.log("too short, discarded")
            return
        }
        asrState = .transcribing
        Task {
            guard let wav = Self.writeWAV(samples, rate: uploadRate) else {
                self.asrState = .failed("could not write audio")
                return
            }
            switch await asr.transcribe(wav: wav) {
            case .text(let text):
                self.liveText = text
                self.asrState = .idle
                self.onTranscript?(text, self.holdWasCommand)
            case .failed(let why):
                self.asrState = .failed(why)
                self.engineNote = why
            }
            try? FileManager.default.removeItem(at: wav)
        }
    }

    /// 16kHz mono 16-bit — smallest thing the endpoint accepts without quality loss.
    nonisolated private static func writeWAV(_ samples: [Float], rate: Double) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "utterance-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
        guard let file = try? AVAudioFile(forWriting: url, settings: settings),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(samples.count))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData?[0].update(from: src.baseAddress!, count: samples.count)
        }
        guard (try? file.write(from: buffer)) != nil else { return nil }
        return url
    }

    // MARK: Metering + capture

    private func startMetering() {
        guard !running, !micDenied else { return }
        let input = engine.inputNode
        let micFormat = input.inputFormat(forBus: 0)
        guard micFormat.channelCount > 0, micFormat.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: uploadRate, channels: 1,
                                         interleaved: false) else { return }

        capture = Self.makeCaptureFile(format: micFormat)
        lastCapture = capture?.url

        Self.installTap(on: input, micFormat: micFormat, target: target,
                        box: meter, file: capture, queue: queue)

        do { try engine.start() } catch { capture = nil; return }
        running = true

        let box = meter
        pump = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let v = box.read()
                self.level = v
                self.waveform.removeFirst()
                self.waveform.append(v)

                // Accumulate the utterance here rather than in the audio thread.
                self.utterance.append(contentsOf: self.queue.drain())
            }
        }
    }

    private func stopMetering() {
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
    nonisolated private static func makeCaptureFile(format: AVAudioFormat) -> AVAudioFile? {
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        let name = stamp.string(from: Date())
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")
        let url = samplesDirectory().appending(path: "utterance-\(name).wav")
        return try? AVAudioFile(forWriting: url, settings: format.settings)
    }

    /// nonisolated so the tap closure is NOT inferred as @MainActor.
    ///
    /// A closure written inside a @MainActor context inherits that isolation, and
    /// `installTap`'s block is not @Sendable so nothing prevents the inference.
    /// Calling it from the realtime audio thread then trips
    /// `_swift_task_checkIsolatedSwift` and traps. This function exists purely to
    /// give the closure a non-isolated home.
    nonisolated private static func installTap(on input: AVAudioInputNode,
                                              micFormat: AVAudioFormat,
                                              target: AVAudioFormat,
                                              box: LevelBox,
                                              file: AVAudioFile?,
                                              queue: SampleQueue) {
        input.removeTap(onBus: 0)   // idempotent; installing twice on a bus traps
        let converter = micFormat == target ? nil : AVAudioConverter(from: micFormat, to: target)

        input.installTap(onBus: 0, bufferSize: 1024, format: micFormat) { buffer, _ in
            // Single writer from the tap thread, which is what AVAudioFile wants.
            try? file?.write(from: buffer)

            if let channel = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                if n > 0 {
                    var sum: Float = 0
                    for i in 0..<n { sum += channel[i] * channel[i] }
                    let rms = (sum / Float(n)).squareRoot()
                    box.write(20 * log10(max(rms, 1e-7)))
                }
            }

            // Hand samples to the queue, never to an actor: this is the realtime
            // audio thread and it must not await anything.
            if let converter {
                if let out = convert(buffer, with: converter, to: target) {
                    queue.append(out)
                }
            } else {
                queue.append(buffer)
            }
        }
    }

    /// The mic rarely runs at the format the analyzer wants, so resample per buffer.
    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer,
                                            with converter: AVAudioConverter,
                                            to target: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)
        else { return nil }

        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}

/// Samples accumulated on the audio thread, drained on main.
///
/// The tap cannot `await`, so it cannot talk to the Parakeet actor directly. This
/// is the buffer between them.
final class SampleQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: n))
        lock.unlock()
    }

    func drain() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let out = samples
        samples.removeAll(keepingCapacity: true)
        return out
    }

    func reset() { lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock() }
}

/// Hand-off between the realtime audio thread and the main actor: dBFS in, 0…1
/// display level out.
///
/// Deliberately outside any actor — the audio tap must not touch isolated state —
/// and the whole mapping lives here so it runs at audio rate rather than at the
/// 30Hz pump, which would alias away the peaks.
///
/// Sized from measurement, not taste. Across four real captures the speech median
/// was **-40 to -51 dBFS**, and the previous `(db + 50) / 50` mapped those to
/// 0.20 down to **0.00** — so on a quiet take the bars sat at their 3pt minimum
/// and the meter looked dead. Two separate faults produced that: the window was
/// far too high at the bottom, and there was no accommodation for the 11 dB spread
/// between takes as mic distance changes. Hence a wider window *and* normalisation
/// against a decaying peak, which is what lets the display fill either way.
private final class LevelBox: @unchecked Sendable {
    /// Below the floor is room noise; above the ceiling is shouting.
    private static let floor: Float = -58
    private static let ceiling: Float = -20
    /// Expands the bottom of the range, which is where speech actually sits.
    private static let gamma: Float = 0.6
    /// Decays slowly, so one loud syllable does not flatten the next second, and
    /// is floored so silence is never normalised up into visible noise.
    private static let peakDecay: Float = 0.995
    private static let minPeak: Float = 0.35

    private let lock = NSLock()
    private var value: Float = 0
    private var peak: Float = minPeak

    func write(_ db: Float) {
        let raw = max(0, min(1, (db - Self.floor) / (Self.ceiling - Self.floor)))
        lock.lock()
        peak = max(raw, peak * Self.peakDecay)
        let incoming = pow(min(1, raw / max(peak, Self.minPeak)), Self.gamma)
        // Fast attack so the meter snaps up with your voice; release quick enough
        // to fall between syllables, which is what reads as actually listening.
        value += (incoming - value) * (incoming > value ? 0.6 : 0.22)
        lock.unlock()
    }

    func read() -> Float {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func reset() { lock.lock(); value = 0; peak = Self.minPeak; lock.unlock() }
}
