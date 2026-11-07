// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// The v3 scheduler loop used by desktop (qt/aqt/reviewer.py), AnkiDroid's
// Reviewer and AnkiMobile: fetch the top of the queue, show it, answer it with
// the precomputed next state, repeat.

import Foundation

public enum Rating: Int, CaseIterable, Sendable {
    case again = 1, hard, good, easy

    var proto: Anki_Scheduler_CardAnswer.Rating {
        switch self {
        case .again: return .again
        case .hard: return .hard
        case .good: return .good
        case .easy: return .easy
        }
    }
}

public struct QueueCounts: Equatable, Sendable {
    public var new: Int
    public var learning: Int
    public var review: Int
    public var total: Int { new + learning + review }
}

/// The card currently being studied.
public struct StudyCard: Sendable {
    public let card: Anki_Cards_Card
    public let queue: Anki_Scheduler_QueuedCards.Queue
    public let states: Anki_Scheduler_SchedulingStates
    public let context: Anki_Scheduler_SchedulingContext
    public let rendered: RenderedCard
    /// Interval labels for Again/Hard/Good/Easy, e.g. ["<1m", "6m", "10m", "4d"].
    public let intervalLabels: [String]
    public let counts: QueueCounts
    public let shownAt: Date
}

public final class StudySession: @unchecked Sendable {
    private let backend: AnkiBackend

    public init(backend: AnkiBackend) {
        self.backend = backend
    }

    /// The next card to study, or nil when the selected deck is finished.
    public func nextCard() throws -> StudyCard? {
        let queued = try backend.getQueuedCards(fetchLimit: 1, intradayLearningOnly: false)
        guard let top = queued.cards.first else { return nil }
        let rendered = try backend.renderCard(id: top.card.id)
        let labels = try backend.describeNextStates(top.states)
        return StudyCard(
            card: top.card,
            queue: top.queue,
            states: top.states,
            context: top.context,
            rendered: rendered,
            intervalLabels: labels,
            counts: QueueCounts(
                new: Int(queued.newCount),
                learning: Int(queued.learningCount),
                review: Int(queued.reviewCount)
            ),
            shownAt: Date()
        )
    }

    /// Record an answer. `timeTaken` is capped the same way desktop does
    /// (the deck's "maximum answer seconds" is applied by the caller if desired).
    public func answer(_ study: StudyCard, rating: Rating, timeTaken: TimeInterval? = nil) throws {
        var answer = Anki_Scheduler_CardAnswer()
        answer.cardID = study.card.id
        answer.currentState = study.states.current
        answer.newState = Self.newState(study.states, rating)
        answer.rating = rating.proto
        answer.answeredAtMillis = Int64(Date().timeIntervalSince1970 * 1000)
        let taken = timeTaken ?? Date().timeIntervalSince(study.shownAt)
        answer.millisecondsTaken = UInt32(max(0, min(taken, 60 * 60)) * 1000)
        try backend.answerCard(answer)
    }

    static func newState(
        _ states: Anki_Scheduler_SchedulingStates, _ rating: Rating
    ) -> Anki_Scheduler_SchedulingState {
        switch rating {
        case .again: return states.again
        case .hard: return states.hard
        case .good: return states.good
        case .easy: return states.easy
        }
    }

    // MARK: Card actions (reviewer menu)

    public func bury(cardIDs: [Int64]) throws {
        try backend.buryOrSuspendCards(cardIds: cardIDs, noteIds: [], mode: .buryUser)
    }

    public func buryNote(noteID: Int64) throws {
        try backend.buryOrSuspendCards(cardIds: [], noteIds: [noteID], mode: .buryUser)
    }

    public func suspend(cardIDs: [Int64]) throws {
        try backend.buryOrSuspendCards(cardIds: cardIDs, noteIds: [], mode: .suspend)
    }

    public func suspendNote(noteID: Int64) throws {
        try backend.buryOrSuspendCards(cardIds: [], noteIds: [noteID], mode: .suspend)
    }

    /// 0 = no flag, 1...7 = red, orange, green, blue, pink, turquoise, purple.
    public func setFlag(_ flag: UInt32, cardIDs: [Int64]) throws {
        try backend.setFlag(cardIds: cardIDs, flag: flag)
    }

    /// Toggle the "marked" tag on a note, as desktop's "Mark Note".
    public func toggleMark(noteID: Int64) throws -> Bool {
        let note = try backend.getNote(nid: noteID)
        let marked = note.tags.contains { $0.lowercased() == "marked" }
        if marked {
            try backend.removeNoteTags(noteIds: [noteID], tags: "marked")
        } else {
            try backend.addNoteTags(noteIds: [noteID], tags: "marked")
        }
        return !marked
    }

    public func deleteNote(noteID: Int64) throws {
        try backend.removeNotes(noteIds: [noteID], cardIds: [])
    }

    /// Undo the last undoable action; returns its localized name, if any.
    @discardableResult
    public func undo() throws -> String? {
        let status = try backend.getUndoStatus()
        guard !status.undo.isEmpty else { return nil }
        try backend.undo()
        return status.undo
    }

    public func undoLabel() throws -> String? {
        let undo = try backend.getUndoStatus().undo
        return undo.isEmpty ? nil : undo
    }
}
