import Foundation
import Observation

/// Everything you have said to the console, and the handful you want to say again.
///
/// A history of dictations rather than of the CLIPBOARD, which is the version worth building. The
/// clipboard here also holds screenshots, region grabs and whatever you copied out of Chrome — junk
/// mixed with intent. What you SAID is all intent, and every row is a thing you meant.
///
/// The action on a row is REPLAY, not paste. `handleTranscript` is already the one place that
/// decides what a spoken sentence means — navigate, run the agent, or insert — so replaying a row
/// through it makes an old sentence behave exactly as it did when you said it, with no second set
/// of rules to keep in sync. That is also what turns a history into a macro pad: favourite "run the
/// tests and tell me what broke" once, and firing it is two presses instead of a sentence.
@Observable
@MainActor
final class Dictations {
    struct Entry: Codable, Identifiable {
        var id: String { text }
        let text: String
        var at: Date
        var favourite: Bool
    }

    /// Newest first. Favourites live in the same list rather than a second one, so a row cannot be
    /// in the history and in the favourites as two objects that disagree about their own text.
    private(set) var entries: [Entry] = []
    private(set) var open = false
    private(set) var index = 0
    /// Which of the two lists is showing. Same Ⓧ toggle the app switcher uses for "show every app",
    /// because it is the same question — the short useful list, or the whole thing.
    private(set) var showsFavourites = false

    /// How many non-favourites to keep. Enough that this morning is still in there, few enough that
    /// scrolling it on a D-pad stays sane.
    private static let cap = 60
    private static let key = "dictations.entries"

    var visible: [Entry] {
        showsFavourites ? entries.filter(\.favourite) : entries
    }

    var selected: Entry? {
        visible.indices.contains(index) ? visible[index] : nil
    }

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = stored
    }

    /// Record something said. Called for commands only — a dictation that was inserted into another
    /// app is text you already have, and the history is for things you might want to DO again.
    func record(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Saying the same thing twice moves it up rather than adding a row. Repeats are the norm —
        // "run the tests" three times in an afternoon — and a history where the top ten rows are
        // the same sentence is a history you stop opening.
        if let existing = entries.firstIndex(where: { $0.text == trimmed }) {
            entries[existing].at = Date()
            let entry = entries.remove(at: existing)
            entries.insert(entry, at: 0)
        } else {
            entries.insert(Entry(text: trimmed, at: Date(), favourite: false), at: 0)
        }
        prune()
        persist()
    }

    /// Ⓨ on a row, the same gesture that favourites an app in the switcher.
    func toggleFavourite() {
        guard let entry = selected,
              let i = entries.firstIndex(where: { $0.text == entry.text }) else { return }
        entries[i].favourite.toggle()
        Diag.log("dictations: \(entries[i].favourite ? "favourited" : "unfavourited") "
                 + "\"\(entry.text.prefix(48))\"")
        persist()
        // Un-favouriting from inside the favourites list removes the row under the cursor, so the
        // index has to come back in range or the selection points past the end.
        clampIndex()
    }

    func toggleView() {
        showsFavourites.toggle()
        index = 0
        Diag.log("dictations: showing \(showsFavourites ? "favourites" : "recent")")
    }

    func show() {
        open = true
        index = 0
        Diag.log("dictations: opened — \(entries.count) entries, "
                 + "\(entries.filter(\.favourite).count) favourited")
    }

    func close() {
        guard open else { return }
        open = false
        Diag.log("dictations: closed")
    }

    func move(_ delta: Int) {
        let n = visible.count
        guard n > 0 else { return }
        index = (index + delta + n) % n
    }

    private func clampIndex() {
        let n = visible.count
        index = n == 0 ? 0 : min(index, n - 1)
    }

    /// Trim the history, NEVER a favourite. A saved macro that quietly disappeared because you did
    /// sixty other things since would be the one failure that makes the feature untrustworthy.
    private func prune() {
        var kept = 0
        entries = entries.filter { entry in
            if entry.favourite { return true }
            kept += 1
            return kept <= Self.cap
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
