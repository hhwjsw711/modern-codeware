import AVFoundation

/// Reading the agent's prose aloud, when asked to.
///
/// The point of the couch console is not looking at the screen, and an agent that only writes still
/// requires you to. This closes that: with speech on you can send it off and hear the answer.
///
/// SPOKEN IN SENTENCES, NOT PARAGRAPHS. Text streams in token by token, so speaking each chunk as
/// it lands produces stuttering nonsense. Speech accumulates until a sentence closes and speaks
/// whole sentences, which is also what makes interruption clean — Ⓑ stops at a boundary rather than
/// mid-word.
///
/// PROSE ONLY. Tool lines, code fences and diagrams are skipped by the caller: "running Bash" read
/// aloud forty times is noise, and a code block read as words is unintelligible. What gets spoken
/// is what a person would actually say.
@MainActor
final class Speech {
    private let synth = AVSpeechSynthesizer()
    private var pending = ""

    var isSpeaking: Bool { synth.isSpeaking }

    /// Feed streamed text. Speaks each complete sentence as it closes; holds the rest.
    func feed(_ chunk: String) {
        pending += chunk
        while let end = Self.sentenceEnd(in: pending) {
            let sentence = String(pending[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            pending = String(pending[end...])
            guard !sentence.isEmpty else { continue }
            enqueue(sentence)
        }
    }

    /// Speak whatever is left even though no terminator arrived — an answer often ends without
    /// one, and dropping the last clause because it lacked a full stop would be worse than
    /// speaking a fragment.
    func flush() {
        let rest = pending.trimmingCharacters(in: .whitespacesAndNewlines)
        pending = ""
        guard !rest.isEmpty else { return }
        enqueue(rest)
    }

    /// Ⓑ. Stops immediately and drops anything queued, because the reason to press it is that you
    /// have heard enough — finishing the current sentence first would feel like being ignored.
    func stop() {
        pending = ""
        guard synth.isSpeaking else { return }
        synth.stopSpeaking(at: .immediate)
        Diag.log("speech: stopped")
    }

    private func enqueue(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        // Slightly quick. Default reads like a screen reader; this is a person telling you what
        // happened, and at ten feet a brisk line is easier to follow than a careful one.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.08
        utterance.postUtteranceDelay = 0.06
        synth.speak(utterance)
    }

    /// End of the first sentence in `text`, or nil. Deliberately simple: a terminator followed by
    /// whitespace. Abbreviations will occasionally split early, which costs a small pause and is
    /// not worth a sentence tokeniser to avoid.
    private static func sentenceEnd(in text: String) -> String.Index? {
        var index = text.startIndex
        while index < text.endIndex {
            if ".!?\n".contains(text[index]) {
                let next = text.index(after: index)
                if next == text.endIndex { return nil }  // may still be mid-sentence; wait
                if text[next].isWhitespace { return next }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
