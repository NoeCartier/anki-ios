// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Pure string transformations used to turn backend-rendered card text into a
// complete HTML page for the reviewer's WKWebView. Ported from AnkiDroid
// (AndroidCardRenderContext, SoundUtils.expandSounds, TypeAnswer) and Anki's
// qt/aqt/reviewer.py. Nothing here touches the backend, so it is unit-testable.

import Foundation

/// A sound/video file or text-to-speech request extracted from card text.
public enum AvTag: Equatable, Sendable {
    case file(String)
    case tts(text: String, lang: String, voices: [String], speed: Float)

    public var isVideo: Bool {
        guard case let .file(name) = self else { return false }
        return AvTag.videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Same list as AnkiDroid's Sound.VIDEO_ONLY_EXTENSIONS.
    static let videoExtensions: Set<String> = ["mp4", "mov", "mpg", "mpeg", "mkv", "avi", "webm", "ogv", "m4v"]
}

public enum CardSide: String, Sendable {
    case question = "q"
    case answer = "a"
}

public enum CardHTML {
    // MARK: - [anki:play:q:0] tags

    static let playTagRegex = try! NSRegularExpression(pattern: #"\[anki:play:(q|a):(\d+)\]"#)

    /// Replace `[anki:play:q:N]` references (produced by the backend's
    /// ExtractAvTags) with replay buttons, or inline <video> for video files.
    /// Buttons link to `playsound:q:N`, which the web view intercepts.
    public static func expandPlayTags(
        _ html: String,
        avTags: [AvTag],
        showButtons: Bool
    ) -> String {
        replace(playTagRegex, in: html) { groups in
            let side = groups[1]
            let index = Int(groups[2]) ?? 0
            if index < avTags.count, case let .file(name) = avTags[index], avTags[index].isVideo {
                let src = escapeAttribute(name)
                return #"<video src="\#(src)" controls playsinline data-play="\#(side):\#(index)" controlsList="nodownload"></video>"#
            }
            guard showButtons else { return "" }
            return """
            <a class="replay-button soundLink" href="playsound:\(side):\(index)" aria-label="Play"><svg class="playImage" viewBox="0 0 64 64"><circle cx="32" cy="32" r="29"/><path d="M56.502,32.301l-37.502,20.101l0.329,-40.804l37.173,20.703Z"/></svg></a>
            """
        }
    }

    /// Parse a `playsound:q:3` link into (side, index).
    public static func parsePlayLink(_ url: String) -> (CardSide, Int)? {
        let parts = url.split(separator: ":")
        guard parts.count == 3, parts[0] == "playsound",
              let side = CardSide(rawValue: String(parts[1])),
              let idx = Int(parts[2]) else { return nil }
        return (side, idx)
    }

    // MARK: - [[type:Field]]

    static let typeAnswerRegex = try! NSRegularExpression(pattern: #"\[\[type:(.+?)\]\]"#)

    public struct TypeAnswerSpec: Equatable, Sendable {
        public var fieldName: String
        /// `cloze:` - compare against the active cloze deletion only.
        public var cloze: Bool
        /// `nc:` - ignore combining characters (accents) when comparing.
        public var combining: Bool
    }

    /// Detect a `[[type:...]]` placeholder and its modifiers, as Anki does in
    /// reviewer.py (`typeAnsFilter`).
    public static func typeAnswerSpec(in html: String) -> TypeAnswerSpec? {
        let range = NSRange(html.startIndex..., in: html)
        guard let m = typeAnswerRegex.firstMatch(in: html, range: range),
              let r = Range(m.range(at: 1), in: html) else { return nil }
        var name = String(html[r])
        var cloze = false
        var combining = true
        // Modifiers may appear in any order, e.g. "nc:cloze:Text".
        while true {
            if name.hasPrefix("cloze:") {
                cloze = true
                name.removeFirst("cloze:".count)
            } else if name.hasPrefix("nc:") {
                combining = false
                name.removeFirst("nc:".count)
            } else {
                break
            }
        }
        return TypeAnswerSpec(fieldName: name, cloze: cloze, combining: combining)
    }

    /// Question side: swap the placeholder for a text input. Typed text is
    /// sent back via the `typeans` message handler when the answer is shown.
    public static func insertTypeAnswerInput(_ html: String, font: String = "", fontSize: Int = 20) -> String {
        let input = """
        <center><input type="text" id="typeans" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false" style="font-family: '\(escapeAttribute(font))'; font-size: \(fontSize)px;" onkeypress="_typeAnsPress(event);"></center>
        """
        return replaceFirst(typeAnswerRegex, in: html, with: input)
    }

    /// Answer side: swap the placeholder for the backend's comparison HTML.
    public static func insertTypeAnswerComparison(_ html: String, comparison: String) -> String {
        replaceFirst(typeAnswerRegex, in: html, with: "<div id=\"typeans\">\(comparison)</div>")
    }

    public static func removeTypeAnswerTags(_ html: String) -> String {
        replace(typeAnswerRegex, in: html) { _ in "" }
    }

    // MARK: - Page assembly

    /// True when the text contains MathJax delimiters, so the page should load
    /// MathJax (as AnkiDroid's MathJax.textContainsMathjax).
    public static func containsMathJax(_ text: String) -> Bool {
        text.contains(#"\("#) || text.contains(#"\["#)
    }

    public struct PageOptions: Sendable {
        public var nightMode: Bool = false
        /// Template ordinal (0-based); body gets `card card{ord+1}` like desktop.
        public var cardOrdinal: Int = 0
        /// Base URL from which bundled assets (card.css, card.js, MathJax) load.
        public var assetBase: String = "anki-media://app/"
        public var extraBodyClasses: [String] = []
        public init() {}
    }

    /// Wrap card content + notetype CSS into the full document loaded by the
    /// reviewer. Mirrors AnkiDroid's card_template.html.
    public static func page(content: String, css: String, options: PageOptions) -> String {
        var bodyClasses = ["card", "card\(options.cardOrdinal + 1)"]
        if options.nightMode { bodyClasses += ["nightMode", "night_mode"] }
        bodyClasses += options.extraBodyClasses
        let mathjax = containsMathJax(content)
            ? """
            <script src="\(options.assetBase)mathjax-config.js"></script>
            <script async src="\(options.assetBase)mathjax/tex-chtml-full.js"></script>
            """
            : ""
        return """
        <!doctype html>
        <html class="mobile ios js\(options.nightMode ? " night-mode" : "")">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <link rel="stylesheet" href="\(options.assetBase)card.css">
        <style>
        \(css)
        </style>
        \(mathjax)
        <script src="\(options.assetBase)card.js"></script>
        </head>
        <body class="\(bodyClasses.joined(separator: " "))">
        <div id="content" dir="auto"><div id="qa">\(content)</div></div>
        </body>
        </html>
        """
    }

    // MARK: - Helpers

    public static func escapeAttribute(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Regex replace where the replacement is computed per match from its
    /// capture groups (index 0 = whole match). Replacement text is literal.
    static func replace(
        _ regex: NSRegularExpression,
        in text: String,
        with transform: ([String]) -> String
    ) -> String {
        let ns = text as NSString
        var result = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            result += transform(groups)
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    static func replaceFirst(_ regex: NSRegularExpression, in text: String, with literal: String) -> String {
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return text
        }
        return ns.replacingCharacters(in: m.range, with: literal)
    }
}
