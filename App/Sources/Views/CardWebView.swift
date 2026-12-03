// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// WKWebView that displays card HTML. Media referenced by cards (<img
// src="x.jpg">) is served from the collection's media folder through the
// `anki-media://media/` scheme; bundled assets (card.css/js, MathJax) through
// `anki-media://app/`.

import SwiftUI
import UniformTypeIdentifiers
import WebKit
#if os(macOS)
import AppKit
typealias CardWebViewRepresentable = NSViewRepresentable
#else
import UIKit
typealias CardWebViewRepresentable = UIViewRepresentable
#endif

enum CardWebMessage {
    case playSound(String)       // "q:0"
    case typedAnswer(String)
    case submitTypedAnswer       // Enter pressed in the type-in box
    case tap
}

struct CardWebView: CardWebViewRepresentable {
    let html: String
    let mediaFolder: URL
    var zoom: Double = 100
    var onMessage: (CardWebMessage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onMessage: onMessage) }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }
    func updateNSView(_ webView: WKWebView, context: Context) {
        updateWebView(webView, coordinator: context.coordinator)
    }
    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        removeMessageHandler(from: webView)
    }
    #else
    func makeUIView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }
    func updateUIView(_ webView: WKWebView, context: Context) {
        updateWebView(webView, coordinator: context.coordinator)
    }
    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        removeMessageHandler(from: webView)
    }
    #endif

    private func makeWebView(coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(
            AnkiSchemeHandler(mediaFolder: mediaFolder),
            forURLScheme: AnkiSchemeHandler.scheme
        )
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(coordinator, name: "anki")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.allowsLinkPreview = false
        #endif
        return webView
    }

    private func updateWebView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.onMessage = onMessage
        guard coordinator.loadedHTML != html else { return }
        coordinator.loadedHTML = html
        webView.pageZoom = zoom / 100
        webView.loadHTMLString(html, baseURL: AnkiSchemeHandler.mediaBase)
    }

    private static func removeMessageHandler(from webView: WKWebView) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "anki")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onMessage: (CardWebMessage) -> Void
        var loadedHTML: String?

        init(onMessage: @escaping (CardWebMessage) -> Void) {
            self.onMessage = onMessage
        }

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "typeans": onMessage(.typedAnswer(body["value"] as? String ?? ""))
            case "typeansSubmit": onMessage(.submitTypedAnswer)
            case "tap": onMessage(.tap)
            default: break
            }
        }

        func webView(
            _: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            if url.scheme == "playsound" {
                onMessage(.playSound(String(url.absoluteString.dropFirst("playsound:".count))))
                return decisionHandler(.cancel)
            }
            if url.scheme == AnkiSchemeHandler.scheme || url.scheme == "about" {
                return decisionHandler(.allow)
            }
            // External links in card content open in the browser.
            if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme) {
                #if os(macOS)
                NSWorkspace.shared.open(url)
                #else
                UIApplication.shared.open(url)
                #endif
            }
            decisionHandler(.cancel)
        }
    }
}

/// Serves collection media and bundled web assets to the card web view.
final class AnkiSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "anki-media"
    static let mediaBase = URL(string: "anki-media://media/")!

    private let mediaFolder: URL
    private let assetsFolder: URL?

    init(mediaFolder: URL) {
        self.mediaFolder = mediaFolder
        assetsFolder = Bundle.main.url(forResource: "web", withExtension: nil)
    }

    func webView(_: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = resolve(url) else {
            return fail(task, code: 404)
        }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return fail(task, code: 404)
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"

        // Honour Range requests so <audio>/<video> can seek and play.
        if let range = task.request.value(forHTTPHeaderField: "Range"),
           let (start, end) = Self.parseRange(range, length: data.count) {
            let slice = data.subdata(in: start..<(end + 1))
            let headers = [
                "Content-Type": mime,
                "Content-Length": "\(slice.count)",
                "Content-Range": "bytes \(start)-\(end)/\(data.count)",
                "Accept-Ranges": "bytes",
            ]
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            task.didReceive(response)
            task.didReceive(slice)
        } else {
            let headers = ["Content-Type": mime, "Content-Length": "\(data.count)", "Accept-Ranges": "bytes"]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            task.didReceive(response)
            task.didReceive(data)
        }
        task.didFinish()
    }

    func webView(_: WKWebView, stop _: WKURLSchemeTask) {}

    /// Map anki-media://media/<name> and anki-media://app/<path> to files,
    /// refusing anything that escapes its root folder.
    private func resolve(_ url: URL) -> URL? {
        let root: URL?
        switch url.host {
        case "media": root = mediaFolder
        case "app": root = assetsFolder
        default: root = nil
        }
        guard let root else { return nil }
        let relative = url.path.removingPercentEncoding ?? url.path
        let file = root.appendingPathComponent(relative).standardizedFileURL
        guard file.path.hasPrefix(root.standardizedFileURL.path + "/") else { return nil }
        return file
    }

    private func fail(_ task: WKURLSchemeTask, code: Int) {
        task.didFailWithError(NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist))
    }

    static func parseRange(_ header: String, length: Int) -> (Int, Int)? {
        guard header.hasPrefix("bytes="), length > 0 else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let start = Int(parts[0]) ?? 0
        let end = min(Int(parts[1]) ?? (length - 1), length - 1)
        guard start <= end else { return nil }
        return (start, end)
    }
}
