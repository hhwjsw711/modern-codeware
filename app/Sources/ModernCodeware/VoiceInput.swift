import AVFoundation
import AppKit
import Observation
import Speech

/// Width of the rolling waveform window. File-scope rather than a static member:
/// referencing `Self` in a stored-property initializer trips the @Observable macro.
let waveformSampleCount = 96

/// Push-to-talk transcription, entirely on-device.
///
/// Uses `SpeechTranscriber` (macOS 26) rather than driving Wispr Flow. Flow
/// worked, but it pastes into whatever field has focus — so reading the text back
/// would have meant a hidden NSTextField and clipboard timing. Native hands us the
/// text as a value, streams volatile results so words appear as they are spoken,
/// and needs no paid seat, no private URL scheme and no third-party process.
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

    private let engine = AVAudioEngine()
    private var running = false
    private let meter = LevelBox()
    private var pump: Timer?
    private var capture: AVAudioFile?

    private var analyzerFormat: AVAudioFormat?
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    /// Terms to bias toward. Set from the projects actually on disk plus a
    /// baseline of domain vocabulary.
    var vocabulary: [String] = Vocabulary.baseline
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    /// Keyed by segment start so a volatile update replaces its own segment
    /// rather than appending a duplicate.
    private var segments: [(start: Double, text: String)] = []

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

    /// Warms the model at launch so the first trigger hold is no slower than the
    /// rest — §1 says be vigilant about every latency on the input path.
    func prepare() async {
        let locale = Locale(identifier: "en-US")
        guard await SpeechTranscriber.installedLocales
            .contains(where: { $0.identifier(.bcp47) == "en-US" }) else {
            engineNote = "en-US speech model not installed"
            return
        }
        // Format resolution only. The transcriber itself is built per utterance:
        // `results` is a single-consumer sequence, so reusing one module across
        // dictations would attach a second consumer on the next hold.
        let probe = Self.makeTranscriber(locale: locale)
        analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])
        if analyzerFormat == nil { engineNote = "no compatible audio format" }
    }

    // MARK: Dictation

    func beginDictation() {
        guard !micDenied, let analyzerFormat else { return }
        liveText = ""
        segments = []
        resultsTask?.cancel()

        // Fresh transcriber each time. Both `transcriber.results` and the input
        // stream are single-consumer; reusing either across utterances attaches a
        // second consumer and the framework traps.
        let t = Self.makeTranscriber(locale: Locale(identifier: "en-US"))
        transcriber = t

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        feed = continuation
        // Bias toward terms this app actually deals in. A general model has no
        // reason to prefer "media_metadata" over the English words it sounds like.
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary

        // init(inputSequence:) begins consuming immediately — do NOT also call
        // start(inputSequence:), which is for analyzers built with init(modules:).
        // Doing both gave the stream two consumers and trapped in analyzeSequence.
        analyzer = SpeechAnalyzer(inputSequence: stream, modules: [t],
                                  analysisContext: context)

        resultsTask = Task { [weak self] in
            do {
                for try await result in t.results {
                    let text = String(result.text.characters)
                    let start = result.range.start.seconds
                    await self?.apply(segment: text, at: start)
                }
            } catch {
                let message = error.localizedDescription
                await MainActor.run { self?.engineNote = message }
            }
        }

        startMetering(convertingTo: analyzerFormat)
    }

    func endDictation() {
        stopMetering()
        feed?.finish()
        feed = nil
        let a = analyzer
        analyzer = nil
        Task { try? await a?.finalizeAndFinishThroughEndOfInput() }
    }

    /// Volatile results arrive repeatedly for the same time range, so segments are
    /// upserted by start time rather than appended.
    private func apply(segment text: String, at start: Double) {
        if let i = segments.firstIndex(where: { abs($0.start - start) < 0.01 }) {
            segments[i].text = text
        } else {
            segments.append((start, text))
            segments.sort { $0.start < $1.start }
        }
        liveText = segments.map(\.text).joined(separator: " ")
    }

    // MARK: Metering + capture

    private func startMetering(convertingTo target: AVAudioFormat) {
        guard !running, !micDenied else { return }
        let input = engine.inputNode
        let micFormat = input.inputFormat(forBus: 0)
        guard micFormat.channelCount > 0, micFormat.sampleRate > 0 else { return }

        capture = Self.makeCaptureFile(format: micFormat)
        lastCapture = capture?.url

        Self.installTap(on: input, micFormat: micFormat, target: target,
                        box: meter, file: capture, feed: feed)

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
    /// `SpeechTranscriber`, not `DictationTranscriber`. The dictation module is
    /// tuned to reproduce the system dictation experience; this is the general
    /// transcription model and ships assets for nine English locales against
    /// dictation's one. Switching was a straight quality win.
    nonisolated static func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale,
                          transcriptionOptions: [],
                          reportingOptions: [.volatileResults],
                          attributeOptions: [])
    }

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
                                              feed: AsyncStream<AnalyzerInput>.Continuation?) {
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
                    // dBFS → 0…1 over a 50 dB window, roughly a voice at
                    // conversational distance.
                    let db = 20 * log10(max(rms, 1e-7))
                    box.write(max(0, min(1, (db + 50) / 50)))
                }
            }

            guard let feed else { return }
            if let converter {
                if let out = convert(buffer, with: converter, to: target) {
                    feed.yield(AnalyzerInput(buffer: out))
                }
            } else {
                feed.yield(AnalyzerInput(buffer: buffer))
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

/// Hand-off between the realtime audio thread and the main actor.
///
/// Deliberately outside any actor: the audio tap must not touch isolated state.
/// Smoothing lives here so it happens at audio rate — fast attack so the meter
/// snaps up with your voice, slow release so it falls back instead of strobing on
/// every syllable.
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
