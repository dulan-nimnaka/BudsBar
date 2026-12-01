import AVFoundation
import Foundation

/// Speech synthesis abstraction decoupling `AVSpeechSynthesizer` for deterministic automated tests.
public protocol SpeechOutputProtocol: Sendable {
    func availableVoices() -> [VoiceOption]
    func speak(_ text: String, voiceIdentifier: String?, volume: Double) async
    func stopSpeaking() async
}

/// Native macOS speech synthesizer built on `AVFoundation.AVSpeechSynthesizer` (`ADR-006`).
public actor AVFoundationSpeechAnnouncer: SpeechOutputProtocol {
    private let synthesizer = AVSpeechSynthesizer()

    public init() {}

    public nonisolated func availableVoices() -> [VoiceOption] {
        AVSpeechSynthesisVoice.speechVoices()
            .map { VoiceOption(id: $0.identifier, name: $0.name, language: $0.language) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func speak(_ text: String, voiceIdentifier: String?, volume: Double) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.volume = Float(min(max(volume, 0.0), 1.0))
        if let voiceIdentifier, !voiceIdentifier.isEmpty,
           let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
            utterance.voice = voice
        }

        synthesizer.speak(utterance)
    }

    public func stopSpeaking() async {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}
