import AVFoundation
import FluidAudio
import Foundation

/// Parakeet TDT via FluidAudio (CoreML). One engine, streaming and biased.
///
/// Replaces Apple's `SpeechTranscriber`, which streams nicely but whose
/// `contextualStrings` biasing is a documented no-op on that module — confirmed by
/// an Apple engineer on the developer forums. It cannot be taught "media_metadata"
/// or "Dimi", which is most of what gets said here.
///
/// `SlidingWindowAsrManager` gives both: `transcriptionUpdates` for live partials
/// and `configureVocabularyBoosting` for a dual-encoder CTC keyword spotter
/// (measured F 91.7% on Earnings22). Parakeet is also FastConformer, so there is
/// no 30-second padding tax — encoder cost is linear in utterance length, which
/// matters when every utterance is three seconds.
actor Parakeet {
    enum State: Equatable, Sendable {
        case idle, loading, ready
        case failed(String)
    }

    private var manager: SlidingWindowAsrManager?
    private var updatesTask: Task<Void, Never>?
    private var streaming = false

    /// CoreML cold-compiles the encoder in seconds, and the cache is invalidated
    /// by every macOS point update — so load at launch, never on first hold.
    func load(vocabulary: [String],
              onState: @escaping @Sendable (State) -> Void) async {
        onState(.loading)
        do {
            // .streaming, not .default: hypothesisChunkSeconds drops 2.0 -> 1.0,
            // so partials arrive every second. With the default, a three-second
            // utterance can finish before a single hypothesis is emitted.
            let m = SlidingWindowAsrManager(config: .streaming)
            let models = try await AsrModels.downloadAndLoad()
            try await m.loadModels(models)

            // Aliases carry most of the value: an identifier is *spoken* as
            // separate words, so "media metadata" has to resolve to
            // "media_metadata" for biasing to do anything.
            let terms = vocabulary.map {
                CustomVocabularyTerm(text: $0, weight: nil,
                                     aliases: Self.aliases(for: $0), tokenIds: nil)
            }
            let ctc = try await CtcModels.downloadAndLoad()
            try await m.configureVocabularyBoosting(
                vocabulary: CustomVocabularyContext(terms: terms), ctcModels: ctc)

            manager = m
            onState(.ready)
        } catch {
            onState(.failed(error.localizedDescription))
        }
    }

    /// Live partials arrive on `onPartial` while held. `onError` exists because
    /// swallowing these made a failed start look identical to a working mic with
    /// nothing to say.
    func begin(onPartial: @escaping @Sendable (String) -> Void,
               onError: @escaping @Sendable (String) -> Void) async {
        guard let manager, !streaming else { return }

        // Subscribe BEFORE starting: `transcriptionUpdates` is a computed property
        // that installs a continuation, so attaching after the stream is running
        // can miss the early hypotheses.
        updatesTask = Task {
            for await update in await manager.transcriptionUpdates {
                onPartial(update.text)
            }
        }

        do {
            try await manager.startStreaming()
            streaming = true
        } catch {
            updatesTask?.cancel()
            updatesTask = nil
            onError("startStreaming: \(error.localizedDescription)")
        }
    }

    /// Takes samples rather than a buffer: `AVAudioPCMBuffer` is not Sendable, so
    /// it cannot cross into the actor. The buffer is rebuilt here from a known
    /// 16kHz mono format, which is what the model wants anyway.
    func feed(_ samples: [Float]) async {
        guard streaming, let manager, !samples.isEmpty,
              let format = Self.modelFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData?[0].update(from: src.baseAddress!, count: samples.count)
        }
        await manager.streamAudio(buffer)
    }

    /// Parakeet runs at 16kHz mono.
    private static let modelFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                   sampleRate: 16_000,
                                                   channels: 1,
                                                   interleaved: false)

    /// Returns the authoritative transcript for the utterance.
    func end(onError: @escaping @Sendable (String) -> Void) async -> String? {
        guard streaming, let manager else { return nil }
        streaming = false
        var text: String?
        do {
            text = try await manager.finish()
        } catch {
            onError("finish: \(error.localizedDescription)")
        }
        updatesTask?.cancel()
        updatesTask = nil
        try? await manager.reset()
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Spoken variants of an identifier — the biaser matches what was heard, not
    /// what was typed.
    private static func aliases(for term: String) -> [String] {
        let spaced = term
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ".", with: " ")
        return spaced == term ? [] : [spaced]
    }
}
