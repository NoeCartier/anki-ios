// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// Plays a card's [sound:] files and {{tts}} tags in sequence, like desktop's
// av_player.

import AnkiKit
import AVFoundation

@MainActor
final class AudioPlayer: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private var queue: [AvTag] = []
    private var player: AVAudioPlayer?
    private let speech = AVSpeechSynthesizer()
    private let mediaFolder: URL

    init(mediaFolder: URL) {
        self.mediaFolder = mediaFolder
        super.init()
        speech.delegate = self
        #if os(iOS)
        // Play even with the silent switch on, like other flashcard apps.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        #endif
    }

    /// Replace whatever is playing with `tags`, played in order.
    func play(_ tags: [AvTag]) {
        stop()
        queue = tags.filter { !$0.isVideo }
        playNext()
    }

    func stop() {
        queue.removeAll()
        player?.stop()
        player = nil
        if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
    }

    private func playNext() {
        guard !queue.isEmpty else { return }
        let tag = queue.removeFirst()
        switch tag {
        case let .file(name):
            let url = mediaFolder.appendingPathComponent(name)
            guard let p = try? AVAudioPlayer(contentsOf: url) else { return playNext() }
            p.delegate = self
            player = p
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            p.play()
        case let .tts(text, lang, voices, speed):
            let utterance = AVSpeechUtterance(string: Self.plainText(text))
            utterance.voice = voices.lazy.compactMap { AVSpeechSynthesisVoice(identifier: $0) }.first
                ?? AVSpeechSynthesisVoice(language: lang.replacingOccurrences(of: "_", with: "-"))
            if speed > 0 {
                utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * speed)
            }
            speech.speak(utterance)
        }
    }

    private static func plainText(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
    }

    nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) {
        Task { @MainActor in self.playNext() }
    }

    nonisolated func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) {
        Task { @MainActor in self.playNext() }
    }
}
