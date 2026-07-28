import AVFoundation
import Foundation

/// Transcription via fal's hosted NVIDIA Nemotron ASR.
///
/// Replaces on-device Parakeet. Measured on real captured utterances: coherent,
/// correctly-cased output where the local paths produced empty strings or
/// mangled technical terms.
///
/// The tradeoff is honest and structural: the sync endpoint returns one result,
/// so there are no live partials. Text lands ~1.3s after release — and that
/// figure is network and queue overhead, not audio length, since a 14.7s clip
/// and a 9.6s clip both measured the same. The waveform carries feedback during
/// the hold instead.
actor FalASR {
    enum State: Equatable, Sendable {
        case idle, transcribing
        case failed(String)
    }

    enum Outcome: Sendable {
        case text(String)
        case failed(String)
    }

    /// Speed/accuracy trade. Measured: `none` 2.4s, `regular` 1.3s, `full` 1.3s
    /// — `regular` is the sweet spot since `full` saves nothing here.
    private let acceleration = "regular"
    private let endpoint = URL(string: "https://fal.run/nvidia/nemotron-asr-multilingual/asr")!
    private let initiate = URL(string: "https://rest.alpha.fal.ai/storage/upload/initiate?storage_type=fal-cdn-v3")!

    /// Read from outside the repo so a key can never be committed. Rotate by
    /// overwriting the file; nothing in the app needs changing.
    static var keyPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/modern-codeware/fal-key")
    }

    private var key: String? {
        guard let raw = try? String(contentsOf: Self.keyPath, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var hasKey: Bool { key != nil }

    /// Text, or a human-readable reason.
    func transcribe(wav: URL) async -> Outcome {
        guard let key else {
            Diag.log("asr: no key at \(Self.keyPath.path)")
            return .failed("no fal key at ~/.config/modern-codeware/fal-key")
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? Int) ?? 0
        Diag.log("asr: begin, \(bytes ?? 0) bytes")
        let t0 = Date()
        do {
            let remote = try await upload(wav, key: key)
            Diag.log("asr: uploaded in \(ms(since: t0))ms -> \(remote)")
            let t1 = Date()
            let text = try await run(audioURL: remote, key: key)
            Diag.log("asr: inference \(ms(since: t1))ms, total \(ms(since: t0))ms")
            Diag.log("asr: text=\(text.debugDescription)")
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .failed("empty transcript") : .text(trimmed)
        } catch {
            Diag.log("asr: FAILED after \(ms(since: t0))ms — \(error)")
            return .failed(error.localizedDescription)
        }
    }

    private func ms(since: Date) -> Int { Int(Date().timeIntervalSince(since) * 1000) }

    // MARK: Wire

    private struct InitiateResponse: Decodable {
        let file_url: String
        let upload_url: String
    }
    private struct ASRResponse: Decodable { let output: String? }

    private func upload(_ file: URL, key: String) async throws -> String {
        var req = URLRequest(url: initiate)
        req.httpMethod = "POST"
        req.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(
            ["content_type": "audio/wav", "file_name": file.lastPathComponent])

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(decoding: data.prefix(400), as: UTF8.self)
            Diag.log("asr: upload-initiate HTTP \(http.statusCode) — \(body)")
            throw NSError(domain: "fal", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "upload HTTP \(http.statusCode)"])
        }
        let slot = try JSONDecoder().decode(InitiateResponse.self, from: data)

        var put = URLRequest(url: URL(string: slot.upload_url)!)
        put.httpMethod = "PUT"
        put.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        _ = try await URLSession.shared.upload(for: put, fromFile: file)
        return slot.file_url
    }

    private func run(audioURL: String, key: String) async throws -> String {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "audio_url": audioURL,
            "language": "en-US",
            "acceleration": acceleration,
        ])
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(decoding: data.prefix(400), as: UTF8.self)
            Diag.log("asr: HTTP \(http.statusCode) — \(body)")
            throw NSError(domain: "fal", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        let decoded = try JSONDecoder().decode(ASRResponse.self, from: data)
        return decoded.output ?? ""
    }
}
