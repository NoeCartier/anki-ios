// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Renders a card's question/answer via the backend, the way pylib's
// TemplateRenderContext + AnkiDroid's AndroidCardRenderContext do it.

import Foundation

public struct RenderedCard: Sendable {
    public var cardID: Int64
    public var ordinal: Int
    public var css: String
    /// Question/answer HTML with `[anki:play:..]` references still in place.
    public var questionText: String
    public var answerText: String
    public var questionAvTags: [AvTag]
    public var answerAvTags: [AvTag]
    /// Present when the template contains `[[type:Field]]`.
    public var typeAnswer: CardHTML.TypeAnswerSpec?
    /// Expected answer for type-in comparison (field or cloze text).
    public var expectedTypedAnswer: String?
}

public extension AnkiBackend {
    func renderCard(id cardID: Int64) throws -> RenderedCard {
        let card = try getCard(cid: cardID)
        let out = try renderExistingCard(cardId: cardID, browser: false, partialRender: false)

        let question = Self.flatten(out.questionNodes)
        let answer = Self.flatten(out.answerNodes)
        let q = try extractAvTags(text: question, questionSide: true)
        let a = try extractAvTags(text: answer, questionSide: false)

        var rendered = RenderedCard(
            cardID: cardID,
            ordinal: Int(card.templateIdx),
            css: out.css,
            questionText: q.text,
            answerText: a.text,
            questionAvTags: q.avTags.map(AvTag.init),
            answerAvTags: a.avTags.map(AvTag.init)
        )

        if let spec = CardHTML.typeAnswerSpec(in: q.text) {
            let note = try getNote(nid: card.noteID)
            let fieldNames = try getFieldNames(ntid: note.notetypeID)
            if let idx = fieldNames.firstIndex(of: spec.fieldName), idx < note.fields.count {
                rendered.typeAnswer = spec
                let raw = note.fields[idx]
                rendered.expectedTypedAnswer = spec.cloze
                    ? try extractClozeForTyping(text: raw, ordinal: card.templateIdx + 1)
                    : raw
            }
        }
        return rendered
    }

    /// With partialRender=false the backend has already applied all filters,
    /// so every node is text; replacement nodes fall back to their current text.
    static func flatten(_ nodes: [Anki_CardRendering_RenderedTemplateNode]) -> String {
        nodes.map { node -> String in
            switch node.value {
            case let .text(t)?: return t
            case let .replacement(r)?: return r.currentText
            case nil: return ""
            }
        }.joined()
    }
}

extension AvTag {
    init(_ proto: Anki_CardRendering_AVTag) {
        switch proto.value {
        case let .soundOrVideo(name)?:
            self = .file(name)
        case let .tts(tts)?:
            self = .tts(text: tts.fieldText, lang: tts.lang, voices: tts.voices, speed: tts.speed)
        case nil:
            self = .file("")
        }
    }
}

/// Builds full reviewer pages from a RenderedCard.
public struct CardPageBuilder: Sendable {
    public var options: CardHTML.PageOptions
    public var showPlayButtons: Bool

    public init(options: CardHTML.PageOptions = .init(), showPlayButtons: Bool = true) {
        self.options = options
        self.showPlayButtons = showPlayButtons
    }

    public func questionPage(_ card: RenderedCard) -> String {
        var html = card.questionText
        html = card.typeAnswer != nil
            ? CardHTML.insertTypeAnswerInput(html)
            : CardHTML.removeTypeAnswerTags(html)
        html = CardHTML.expandPlayTags(html, avTags: card.questionAvTags, showButtons: showPlayButtons)
        return page(html, card)
    }

    /// - Parameter comparison: HTML from the backend's CompareAnswer, if the
    ///   card has a type-in field.
    public func answerPage(_ card: RenderedCard, comparison: String?) -> String {
        var html = card.answerText
        if let comparison, card.typeAnswer != nil {
            html = CardHTML.insertTypeAnswerComparison(html, comparison: comparison)
        } else {
            html = CardHTML.removeTypeAnswerTags(html)
        }
        html = CardHTML.expandPlayTags(html, avTags: card.answerAvTags, showButtons: showPlayButtons)
        return page(html, card)
    }

    private func page(_ content: String, _ card: RenderedCard) -> String {
        var opts = options
        opts.cardOrdinal = card.ordinal
        return CardHTML.page(content: content, css: card.css, options: opts)
    }
}
