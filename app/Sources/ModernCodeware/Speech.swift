import AVFoundation

/// Reading the agent's prose aloud, in a voice worth listening to.
///
/// The point of the couch console is not looking at the screen, and an agent that only writes still
/// requires you to. This closes that: with speech on you can send it off and hear the answer.
///
/// ELEVEN V3 THROUGH FAL, not AVSpeechSynthesizer. The system synthesiser was the obvious first
/// choice — on-device, instant, free — and the reason it lost is that the good macOS voices are
/// optional downloads and this machine has none of them: forty-one English voices installed, zero
/// enhanced, zero premium. What it actually produced was Samantha compact, which nobody wants
/// narrating their afternoon. A remote model costs latency and money and is still the right call,
/// because a voice you avoid turning on is worth nothing.
///
/// THE LATENCY IS HIDDEN BY THE STREAM, not eliminated. Measured against fal: 2.0s for a short
/// sentence, 3.8s for a 97-character one. That would be intolerable if it were dead time, and it is
/// not — synthesis starts the moment the FIRST sentence closes, while the agent is still writing
/// the rest, so the wait overlaps generation instead of following it. After that the pipeline stays
/// ahead: 97 characters is roughly six seconds of speech produced in under four, so playback never
/// catches up with the queue.
///
/// SPOKEN IN SENTENCES. Text streams in token by token, so speaking each chunk as it lands would
/// produce stuttering nonsense — and here it would also mean one billed request per token. Cutting
/// at sentence boundaries is also what makes interruption clean: Ⓑ stops at a boundary, never
/// mid-word.
///
/// NO FALLBACK. If fal is unreachable the console says nothing and logs why. Quietly dropping to
/// the system voice would mean the thing you hear silently changes identity on a bad network, and
/// a narrator that is sometimes one person and sometimes another is worse than silence.
@MainActor
final class Speech: NSObject, AVAudioPlayerDelegate {
    /// Voice and stability. Not in the radial yet — one hardcoded voice you recognise is better
    /// than a setting nobody has a reason to change until they have lived with the default.
    private static let voice = "Brian"
    private static let stability = 0.5
    private static let endpoint = URL(string: "https://fal.run/fal-ai/elevenlabs/tts/eleven-v3")!

    /// Raw markdown received and not yet cut into a spoken sentence.
    private var pending = ""
    /// Sentences rendered and waiting to be synthesised, in order.
    private var toSynthesise: [String] = []
    /// Finished audio waiting to be played, in order.
    private var toPlay: [Data] = []
    private var synthesising = false
    private var player: AVAudioPlayer?

    /// Playback rate, from the radial.
    ///
    /// Sped up HERE rather than asked for from the model: the endpoint takes no speed parameter, so
    /// the only other option would be re-synthesising to change it. AVAudioPlayer time-stretches
    /// and keeps the pitch, so 1.5× is the same voice talking faster rather than a chipmunk — which
    /// is the whole difference between a usable setting and a joke.
    var rate: Float = 1.0 {
        didSet {
            // Applied to what is ALREADY playing, not just the next clip. You reach for this in the
            // middle of a long answer, and a speed change that waits for the next sentence feels
            // like the button did not work.
            player?.rate = rate
        }
    }

    /// Bumped by `stop()`. A request already in flight cannot be un-sent, so its result is checked
    /// against this on arrival and dropped if the generation moved on — otherwise pressing Ⓑ goes
    /// quiet and then, three seconds later, says one more sentence.
    private var generation = 0

    var isSpeaking: Bool {
        player?.isPlaying == true || !toPlay.isEmpty || synthesising || !toSynthesise.isEmpty
    }

    /// Feed streamed markdown. Cuts complete sentences off the front, renders each to speech, and
    /// starts the pipeline.
    func feed(_ chunk: String) {
        pending += chunk
        while let end = Self.sentenceEnd(in: pending) {
            let raw = String(pending[..<end])
            pending = String(pending[end...])
            enqueue(SpokenText.render(raw))
        }
    }

    /// Speak whatever is left even though no terminator arrived — an answer often ends without one,
    /// and dropping the last clause because it lacked a full stop would be worse than speaking a
    /// fragment.
    func flush() {
        let rest = pending
        pending = ""
        enqueue(SpokenText.render(rest))
        // The end of the answer is the one point where a part-full batch must go out regardless of
        // size, or the last sentence or two of every reply is silently never spoken.
        flushBatch()
    }

    /// Ⓑ. Stops immediately and drops everything queued, because the reason to press it is that you
    /// have heard enough — finishing the current sentence first would feel like being ignored.
    func stop() {
        generation += 1
        pending = ""
        batch = ""
        toSynthesise.removeAll()
        toPlay.removeAll()
        synthesising = false
        guard player != nil else { return }
        player?.stop()
        player = nil
        Diag.log("speech: stopped")
    }

    /// Smallest utterance worth its own request, once the voice is already talking.
    ///
    /// Every request costs about two seconds of fixed overhead no matter how short the text, so a
    /// heading like "Done." became a two-second round trip to say one word — and then the sentence
    /// after it needed its own. Batching to roughly a breath's worth of speech cuts the request
    /// count several-fold and reads far better: Eleven v3 phrases across a whole clip, so a longer
    /// one has natural rhythm where a string of tiny ones has a seam at every full stop.
    ///
    /// The FIRST utterance skips this. It sets how long you wait before hearing anything at all,
    /// and by the time it is playing the pipeline is ahead of the ear anyway.
    private static let batchChars = 180

    private var batch = ""

    private func enqueue(_ text: String) {
        // Rendering drops code, tables and rules outright, so an empty result is the NORMAL
        // outcome for a chunk that was a fenced block — not an error, and not worth a request.
        guard !text.isEmpty else { return }
        batch += batch.isEmpty ? text : " " + text
        // `isSpeaking` rather than a "have we started" flag: it is already the question being
        // asked — is anything on its way to the ear — and a separate flag would be a second
        // answer to it that could disagree.
        if !isSpeaking || batch.count >= Self.batchChars { flushBatch() }
    }

    private func flushBatch() {
        guard !batch.isEmpty else { return }
        toSynthesise.append(batch)
        batch = ""
        pumpSynthesis()
    }

    /// One request at a time, in order. Serial rather than parallel for two reasons: it keeps the
    /// finished clips in order without any sequencing bookkeeping, and it is already faster than
    /// playback, so parallelism would buy nothing but a way to say sentences out of order.
    private func pumpSynthesis() {
        guard !synthesising, !toSynthesise.isEmpty else { return }
        let text = toSynthesise.removeFirst()
        let mine = generation
        synthesising = true
        Task { [weak self] in
            let audio = await Self.synthesise(text)
            guard let self, mine == self.generation else { return }
            self.synthesising = false
            if let audio { self.toPlay.append(audio); self.pumpPlayback() }
            self.pumpSynthesis()
        }
    }

    private func pumpPlayback() {
        guard player == nil, !toPlay.isEmpty else { return }
        let data = toPlay.removeFirst()
        guard let next = try? AVAudioPlayer(data: data) else {
            Diag.log("speech: undecodable audio, \(data.count) bytes")
            pumpPlayback()
            return
        }
        next.delegate = self
        // Both, in this order. `rate` is ignored unless rate adjustment was enabled BEFORE play(),
        // so setting only the rate silently plays everything at 1×.
        next.enableRate = true
        next.rate = rate
        player = next
        next.play()
    }

    /// AVAudioPlayer is not Sendable, so the finished player cannot cross into the hop — only the
    /// fact that A player finished. That is enough: playback is serial, so whoever finished is by
    /// definition the current one.
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.player = nil
            self.pumpPlayback()
        }
    }

    /// POST the text, then fetch the mp3 the response points at. Two round trips because that is
    /// what the endpoint returns — a URL, not bytes.
    private static func synthesise(_ text: String) async -> Data? {
        guard let key = credential("fal-key") else {
            Diag.log("speech: no fal-key in ~/.config/modern-codeware — nothing will be spoken")
            return nil
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "voice": voice,
            "stability": stability,
            "apply_text_normalization": "auto",
        ])
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                Diag.log("speech: fal \(code) — \(String(decoding: body.prefix(180), as: UTF8.self))")
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let audio = json["audio"] as? [String: Any],
                  let urlString = audio["url"] as? String,
                  let url = URL(string: urlString) else {
                Diag.log("speech: fal 200 with no audio url")
                return nil
            }
            let (clip, _) = try await URLSession.shared.data(from: url)
            Diag.log("speech: \(text.count) chars -> \(clip.count / 1024)KB")
            return clip
        } catch {
            Diag.log("speech: fal request failed — \(error.localizedDescription)")
            return nil
        }
    }

    /// Same place every other credential in this app lives.
    private static func credential(_ name: String) -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/modern-codeware/\(name)")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// End of the first sentence in `text`, or nil.
    ///
    /// Deliberately simple, with one exception it cannot do without: a terminator INSIDE A FENCED
    /// CODE BLOCK is not a sentence end. Cutting there would hand the renderer half a fence, which
    /// parses as a paragraph — so the code it is supposed to skip gets read out instead.
    private static func sentenceEnd(in text: String) -> String.Index? {
        var index = text.startIndex
        var fenced = false
        while index < text.endIndex {
            if text[index] == "`", text[index...].hasPrefix("```") {
                fenced.toggle()
                index = text.index(index, offsetBy: 3)
                continue
            }
            if !fenced, ".!?\n".contains(text[index]) {
                let next = text.index(after: index)
                if next == text.endIndex { return nil }  // may still be mid-sentence; wait
                if text[next].isWhitespace { return next }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
