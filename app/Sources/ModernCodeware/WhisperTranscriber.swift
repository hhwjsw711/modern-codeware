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
                    let loaded = PipelineBox(value: try await Self.buildPipeline(modelID: modelID))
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

    /// Prefer an already-cached local model folder (`download: false`) so launches work offline
    /// without hitting HuggingFace's file-list endpoint on every startup. Falls back to remote
    /// download if the cache is absent, incomplete, or fails to load.
    private static func buildPipeline(modelID: String) async throws -> WhisperKit {
        if modelID.hasPrefix("/") || modelID.hasPrefix("~") {
            let expanded = (modelID as NSString).expandingTildeInPath
            Diag.log("whisper: loading \(modelID) from local path (\(expanded))…")
            let config = WhisperKitConfig(
                modelFolder: expanded, verbose: false, prewarm: true, load: true, download: false)
            return try await WhisperKit(config)
        }

        if let folder = cachedModelFolder(for: modelID) {
            Diag.log("whisper: loading \(modelID) from local cache (\(folder.path))…")
            let localConfig = WhisperKitConfig(
                modelFolder: folder.path, verbose: false, prewarm: true, load: true, download: false)
            do {
                return try await WhisperKit(localConfig)
            } catch {
                Diag.log("whisper: local cache load failed (\(error.localizedDescription)); falling back to remote download")
            }
        }

        Diag.log("whisper: downloading \(modelID)…")
        let remoteConfig = WhisperKitConfig(model: modelID, verbose: false, prewarm: true, load: true)
        return try await WhisperKit(remoteConfig)
    }

    private static func cachedModelFolder(for modelID: String) -> URL? {
        let fm = FileManager.default
        guard !modelID.isEmpty, !modelID.contains("/"), modelID != ".", modelID != "..",
              let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let repoDir = docs.appending(path: "huggingface/models/argmaxinc/whisperkit-coreml")

        // Map shorthands deterministically to argmaxinc/whisperkit-coreml's exact directory
        // families (`openai_whisper-*` and `distil-whisper_distil-*`). Scanning cached folders
        // by suffix alone would let a cached `distil-whisper_*` folder hijack an unqualified
        // shorthand like `large-v3` or `large-v3_turbo`, which WhisperKit resolves remotely to
        // `openai_whisper-*`.
        var candidates = [modelID]
        if modelID.hasPrefix("whisper-") {
            candidates.append("openai_\(modelID)")
        } else if modelID.hasPrefix("distil-") {
            candidates.append("distil-whisper_\(modelID)")
        } else if !modelID.hasPrefix("openai_whisper-"), !modelID.hasPrefix("distil-whisper_") {
            candidates.append("openai_whisper-\(modelID)")
        }

        for name in candidates {
            let folder = repoDir.appending(path: name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            if !hasIncompleteDownload(for: name, in: repoDir), isCompleteModelFolder(folder) {
                return folder
            }
        }
        return nil
    }

    private static func hasIncompleteDownload(for variantDirName: String, in repoDir: URL) -> Bool {
        let fm = FileManager.default
        let cacheDir = repoDir
            .appending(path: ".cache/huggingface/download/\(variantDirName)")
            .resolvingSymlinksInPath()
        guard let enumerator = fm.enumerator(at: cacheDir, includingPropertiesForKeys: nil) else {
            return false
        }
        let cachePrefix = cacheDir.path.hasSuffix("/") ? cacheDir.path : cacheDir.path + "/"
        let modelDir = repoDir.appending(path: variantDirName)
        for case let url as URL in enumerator where url.pathExtension == "incomplete" {
            // HubApi names partials `<relativeFile>.<etag>.incomplete` and does not prune old ones
            // when a subsequent run finalizes the file under a new ETag or short-circuits on commit.
            let stripped = url.resolvingSymlinksInPath().deletingPathExtension().deletingPathExtension().path
            if stripped.hasPrefix(cachePrefix) {
                let relPath = String(stripped.dropFirst(cachePrefix.count))
                let targetPath = modelDir.appending(path: relPath).path
                let metaPath = cacheDir.appending(path: relPath + ".metadata").path
                if !relPath.isEmpty, fm.fileExists(atPath: targetPath), fm.fileExists(atPath: metaPath) {
                    continue
                }
            }
            return true
        }
        return false
    }

    private static func isCompleteModelFolder(_ folder: URL) -> Bool {
        let fm = FileManager.default
        for name in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
            let compiled = folder.appending(path: "\(name).mlmodelc")
            let package = folder.appending(path: "\(name).mlpackage")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: compiled.path, isDirectory: &isDir), isDir.boolValue {
                let hasCoreMLData = fm.fileExists(atPath: compiled.appending(path: "coremldata.bin").path)
                let hasWeights = fm.fileExists(atPath: compiled.appending(path: "weights/weight.bin").path)
                    || fm.fileExists(atPath: compiled.appending(path: "model.espresso.weights").path)
                if !hasCoreMLData || !hasWeights { return false }
            } else if fm.fileExists(atPath: package.path, isDirectory: &isDir), isDir.boolValue {
                continue
            } else {
                return false
            }
        }
        return true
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
