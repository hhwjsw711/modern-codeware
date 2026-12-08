import Foundation
import os
import WhisperKit

/// On-device speech-to-text via WhisperKit (CoreML on the Apple Neural Engine).
///
/// Replaces the fal hosted ASR. It takes the 16kHz mono float samples VoiceInput already
/// captures and hands them straight to WhisperKit — no WAV, no upload, no API key, and no
/// network after the one-time model download. Measured against fal on this machine: markedly
/// better transcripts at ~0.2–0.8s, which is why the hosted path is gone.
///
/// The surface deliberately mirrors the old FalASR — `State`, `Outcome`, `prepare()` — so
/// swapping the engine touched only this file and a few lines of VoiceInput.
///
/// A class, not an actor: WhisperKit's `transcribe` is nonisolated, and under Swift 6 strict
/// concurrency an actor cannot hand its isolated pipeline to it without a data-race error
/// (parrot sidesteps this only by building at the 5.9 language mode). Model loading is still
/// synchronized via `stateLock` + a single shared in-flight `Task`, so startup `prepare()` and
/// an early `transcribe()` share one download/load instead of racing on `pipeline` or cache files.
final class WhisperTranscriber: Sendable {
    enum State: Equatable, Sendable {
        case idle, transcribing
        case failed(String)
    }

    enum Outcome: Sendable {
        case text(String)
        case failed(String)
    }

    /// WhisperKit itself is not declared Sendable, though VoiceInput drives transcription serially
    /// once loaded. Wrapping only the loaded pipeline keeps WhisperTranscriber strictly Sendable.
    private struct PipelineBox: @unchecked Sendable {
        let value: WhisperKit
    }

    private struct LoadState: Sendable {
        var pipeline: PipelineBox?
        var inFlight: Task<PipelineBox, Error>?
    }

    /// Multilingual Whisper model by default so Chinese, English, and mixed dictation all work.
    /// Overridable via ~/.config/modern-codeware/whisper-model (e.g. openai_whisper-base.en for
    /// faster English-only transcription, or openai_whisper-large-v3_turbo for higher accuracy).
    private let modelID: String = WhisperTranscriber.config("whisper-model") ?? "openai_whisper-small"
    /// Optional ISO language code (e.g. "zh" or "en") via ~/.config/modern-codeware/whisper-language.
    /// When nil, WhisperKit runs language detection on each utterance instead of defaulting to English.
    private let languageOverride: String? = WhisperTranscriber.config("whisper-language")
    private let stateLock = OSAllocatedUnfairLock(initialState: LoadState())

    private static func config(_ name: String) -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/modern-codeware/\(name)")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Load (downloading first if needed) once at startup, so the first hold is not blocked
    /// on a cold model load. Safe to call concurrently — callers share the same in-flight load.
    func prepare() async {
        do { _ = try await load() }
        catch { Diag.log("whisper: prepare failed — \(error.localizedDescription)") }
    }

    private func load() async throws -> WhisperKit {
        enum Action {
            case ready(PipelineBox)
            case wait(Task<PipelineBox, Error>)
        }

        let action: Action = stateLock.withLock { state in
            if let pipeline = state.pipeline {
                return .ready(pipeline)
            }
            if let existing = state.inFlight {
                return .wait(existing)
            }
            let modelID = self.modelID
            let task = Task<PipelineBox, Error> { [weak self] in
                do {
                    Diag.log("whisper: loading \(modelID)…")
                    let config = WhisperKitConfig(model: modelID, verbose: false, prewarm: true, load: true)
                    let loaded = PipelineBox(value: try await WhisperKit(config))
                    self?.stateLock.withLock { state in
                        state.pipeline = loaded
                        state.inFlight = nil
                    }
                    Diag.log("whisper: \(modelID) ready")
                    return loaded
                } catch {
                    self?.stateLock.withLock { state in
                        state.inFlight = nil
                    }
                    throw error
                }
            }
            state.inFlight = task
            return .wait(task)
        }

        switch action {
        case .ready(let box):
            return box.value
        case .wait(let task):
            return try await task.value.value
        }
    }

    /// Transcribe 16kHz mono samples. Awaits the shared model load if `prepare()` has not
    /// finished yet, so a very early hold still works without starting a duplicate download.
    func transcribe(_ samples: [Float]) async -> Outcome {
        do {
            let pipeline = try await load()
            // WhisperKit's default DecodingOptions sets detectLanguage = !usePrefillPrompt (false),
            // which silently prefills <|en|> even on a multilingual model when language is nil.
            let options = DecodingOptions(
                language: languageOverride,
                detectLanguage: languageOverride == nil
            )
            let results = try await pipeline.transcribe(audioArray: samples, decodeOptions: options)
            let raw = results.map(\.text).joined(separator: " ")
            return .text(Self.sanitize(raw))
        } catch {
            Diag.log("whisper: transcribe failed — \(error.localizedDescription)")
            return .failed(error.localizedDescription)
        }
    }

    /// Strip Whisper's non-speech bracket tokens — [BLANK_AUDIO], (silence), <|nospeech|>,
    /// *noise* — which it emits literally on silence, and collapse whitespace. Without this a
    /// stray press would "transcribe" to "[BLANK_AUDIO]" and fire that at the router.
    static func sanitize(_ text: String) -> String {
        let patterns = [#"\[[^\]]*\]"#, #"\([^)]*\)"#, #"<\|[^|]*\|>"#, #"\*[^*]*\*"#]
        var out = text
        for p in patterns {
            out = out.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
