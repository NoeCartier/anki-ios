// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Small conveniences over the generated API used by the app's screens.

import Foundation

// MARK: - Decks

/// One visible row of the deck list (AnkiDroid's DeckPicker / desktop's
/// deck browser), produced by flattening the backend's deck tree.
public struct DeckRow: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let name: String
    public let fullName: String
    public let depth: Int
    public let hasChildren: Bool
    public let collapsed: Bool
    public let filtered: Bool
    public let newCount: Int
    public let learnCount: Int
    public let reviewCount: Int
}

public extension Anki_Decks_DeckTreeNode {
    /// Depth-first rows, skipping children of collapsed decks. The root node
    /// (id 0) is not included. The "Default" deck is hidden when it is empty
    /// and other decks exist, like desktop.
    func visibleRows() -> [DeckRow] {
        var rows: [DeckRow] = []
        func walk(_ node: Anki_Decks_DeckTreeNode, depth: Int, parentPath: String) {
            let full = parentPath.isEmpty ? node.name : parentPath + "::" + node.name
            rows.append(DeckRow(
                id: node.deckID,
                name: node.name,
                fullName: full,
                depth: depth,
                hasChildren: !node.children.isEmpty,
                collapsed: node.collapsed,
                filtered: node.filtered,
                newCount: Int(node.newCount),
                learnCount: Int(node.learnCount),
                reviewCount: Int(node.reviewCount)
            ))
            if !node.collapsed {
                node.children.forEach { walk($0, depth: depth + 1, parentPath: full) }
            }
        }
        for child in children {
            let isEmptyDefault = child.deckID == 1 && child.children.isEmpty
                && child.totalIncludingChildren == 0 && children.count > 1
            if !isEmptyDefault {
                walk(child, depth: 0, parentPath: "")
            }
        }
        return rows
    }
}

public extension AnkiBackend {
    func deckRows() throws -> [DeckRow] {
        try deckTree(now: Int64(Date().timeIntervalSince1970)).visibleRows()
    }

    /// Create a normal deck; "::" in the name creates nested decks.
    @discardableResult
    func createDeck(named name: String) throws -> Int64 {
        var deck = try newDeck()
        deck.name = name
        return try addDeck(deck).id
    }

    func toggleCollapsed(deckID: Int64, collapsed: Bool) throws {
        try setDeckCollapsed(deckId: deckID, collapsed: collapsed, scope: .reviewer)
    }
}

// MARK: - Notes

public struct NoteDraft: Sendable {
    public var notetypeID: Int64
    public var deckID: Int64
    public var fieldNames: [String]
    public var fields: [String]
    public var tags: [String]
}

public extension AnkiBackend {
    /// Defaults for the Add screen: last used notetype and deck.
    func newNoteDraft(currentDeck: Int64 = 0) throws -> NoteDraft {
        let defaults = try defaultsForAdding(homeDeckOfCurrentReviewCard: currentDeck)
        return try noteDraft(notetypeID: defaults.notetypeID, deckID: defaults.deckID)
    }

    func noteDraft(notetypeID: Int64, deckID: Int64) throws -> NoteDraft {
        let names = try getFieldNames(ntid: notetypeID)
        return NoteDraft(
            notetypeID: notetypeID,
            deckID: deckID,
            fieldNames: names,
            fields: Array(repeating: "", count: names.count),
            tags: []
        )
    }

    /// Adds the note and returns its id. Throws if no cards would be generated
    /// (e.g. empty first field), with a localized backend message.
    @discardableResult
    func add(_ draft: NoteDraft) throws -> Int64 {
        var note = try newNote(ntid: draft.notetypeID)
        note.fields = draft.fields
        note.tags = draft.tags
        return try addNote(note: note, deckId: draft.deckID).noteID
    }

    func update(noteID: Int64, fields: [String], tags: [String]) throws {
        var note = try getNote(nid: noteID)
        note.fields = fields
        note.tags = tags
        try updateNotes(notes: [note], skipUndoEntry: false)
    }
}

// MARK: - Browser

public struct BrowserRowModel: Identifiable, Sendable {
    public let id: Int64
    public let columns: [String]
    public let color: Anki_Search_BrowserRow.Color
}

public extension AnkiBackend {
    /// Card search using Anki's search syntax ("deck:French is:due tag:verb").
    func searchCardRows(_ query: String, limit: Int = 500) throws -> [BrowserRowModel] {
        // Columns shown on mobile: sort field (question), deck, due.
        try setActiveBrowserColumns(vals: ["noteFld", "deck", "cardDue"])
        let ids = try searchCards(search: query, order: Anki_Search_SortOrder())
        return try ids.prefix(limit).map { id in
            let row = try browserRowForId(val: id)
            return BrowserRowModel(id: id, columns: row.cells.map(\.text), color: row.color)
        }
    }
}

// MARK: - Import / export

public extension AnkiBackend {
    /// Import a shared deck (.apkg) using the collection's saved import options.
    func importDeckPackage(at url: URL) throws -> Anki_ImportExport_ImportResponse {
        let options = try getImportAnkiPackagePresets()
        return try importAnkiPackage(packagePath: url.path, options: options)
    }
}

public extension Anki_ImportExport_ImportResponse {
    var summary: String {
        let log = self.log
        var parts: [String] = []
        if !log.new.isEmpty { parts.append("\(log.new.count) new") }
        if !log.updated.isEmpty { parts.append("\(log.updated.count) updated") }
        if !log.duplicate.isEmpty { parts.append("\(log.duplicate.count) duplicates skipped") }
        if !log.conflicting.isEmpty { parts.append("\(log.conflicting.count) conflicting") }
        return parts.isEmpty ? "Nothing imported" : parts.joined(separator: ", ")
    }
}

// MARK: - Deck options

/// The subset of deck options editable on mobile.
public struct SimpleDeckOptions: Equatable, Sendable {
    public var presetName: String
    public var newPerDay: UInt32
    public var reviewsPerDay: UInt32
    public var learnSteps: [Float]
    public var relearnSteps: [Float]
    public var maximumInterval: UInt32
    public var desiredRetention: Float
    public var buryNew: Bool
    public var buryReviews: Bool
    public var fsrsEnabled: Bool
    public var presetUsedBy: UInt32
}

public extension AnkiBackend {
    func simpleDeckOptions(deckID: Int64) throws -> SimpleDeckOptions {
        let info = try getDeckConfigsForUpdate(did: deckID)
        guard let entry = info.allConfig.first(where: { $0.config.id == info.currentDeck.configID }) else {
            throw BackendError(kind: .notFoundError, message: "deck preset not found")
        }
        let c = entry.config.config
        return SimpleDeckOptions(
            presetName: entry.config.name,
            newPerDay: c.newPerDay,
            reviewsPerDay: c.reviewsPerDay,
            learnSteps: c.learnSteps,
            relearnSteps: c.relearnSteps,
            maximumInterval: c.maximumReviewInterval,
            desiredRetention: c.desiredRetention,
            buryNew: c.buryNew,
            buryReviews: c.buryReviews,
            fsrsEnabled: info.fsrs,
            presetUsedBy: entry.useCount
        )
    }

    /// Saves changes to the deck's preset (affecting every deck using it),
    /// through the same UpdateDeckConfigs RPC the desktop options screen uses.
    func saveSimpleDeckOptions(_ options: SimpleDeckOptions, deckID: Int64) throws {
        let info = try getDeckConfigsForUpdate(did: deckID)
        guard var config = info.allConfig.first(where: { $0.config.id == info.currentDeck.configID })?.config else {
            throw BackendError(kind: .notFoundError, message: "deck preset not found")
        }
        config.name = options.presetName
        config.config.newPerDay = options.newPerDay
        config.config.reviewsPerDay = options.reviewsPerDay
        config.config.learnSteps = options.learnSteps
        config.config.relearnSteps = options.relearnSteps
        config.config.maximumReviewInterval = options.maximumInterval
        config.config.desiredRetention = options.desiredRetention
        config.config.buryNew = options.buryNew
        config.config.buryReviews = options.buryReviews
        try updateDeckConfigs(
            targetDeckId: deckID,
            configs: [config],
            removedConfigIds: [],
            mode: .normal,
            cardStateCustomizer: info.cardStateCustomizer,
            limits: info.currentDeck.limits,
            newCardsIgnoreReviewLimit: info.newCardsIgnoreReviewLimit,
            fsrs: options.fsrsEnabled,
            applyAllParentLimits: info.applyAllParentLimits,
            fsrsReschedule: false,
            fsrsHealthCheck: info.fsrsHealthCheck
        )
    }
}

/// Parses "1m 10m 1d" style learning steps (minutes, with optional s/m/h/d
/// suffix) into minutes, the unit Anki stores.
public enum StepsFormatter {
    public static func parse(_ text: String) -> [Float]? {
        var out: [Float] = []
        for token in text.split(whereSeparator: { $0 == " " || $0 == "," }) {
            var t = token.lowercased()
            var factor: Float = 1
            if let last = t.last, "smhd".contains(last) {
                factor = ["s": 1.0 / 60, "m": 1, "h": 60, "d": 1440][String(last)]!
                t.removeLast()
            }
            guard let v = Float(t), v > 0 else { return nil }
            out.append(v * factor)
        }
        return out
    }

    public static func format(_ steps: [Float]) -> String {
        steps.map { m -> String in
            if m < 1 { return "\(Int((m * 60).rounded()))s" }
            if m >= 1440, m.truncatingRemainder(dividingBy: 1440) == 0 { return "\(Int(m / 1440))d" }
            if m >= 60, m.truncatingRemainder(dividingBy: 60) == 0 { return "\(Int(m / 60))h" }
            return m == m.rounded() ? "\(Int(m))m" : "\(m)m"
        }.joined(separator: " ")
    }
}
