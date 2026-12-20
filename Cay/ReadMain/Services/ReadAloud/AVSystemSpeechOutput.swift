@preconcurrency import AVFoundation
import Foundation

@MainActor
final class AVSystemSpeechOutput: NSObject, SystemSpeechOutput {
    var onEvent: ((SystemSpeechOutputEvent) -> Void)?

    private let synthesizer: AVSpeechSynthesizer
    private nonisolated let delegateEvents: ReadAloudEventChannel<AVSystemSpeechDelegateEvent>
    private var delegateEventTask: Task<Void, Never>?
    private var requestIDs: [ObjectIdentifier: UUID] = [:]

    init(synthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer()) {
        self.synthesizer = synthesizer
        let delegateEvents = ReadAloudEventChannel<AVSystemSpeechDelegateEvent>()
        self.delegateEvents = delegateEvents
        super.init()
        delegateEventTask = Task { @MainActor [weak self, stream = delegateEvents.stream] in
            for await event in stream {
                guard let self else { return }
                handle(event)
            }
        }
        synthesizer.delegate = self
    }

    deinit {
        delegateEvents.finish()
        delegateEventTask?.cancel()
    }

    func enqueue(_ request: SystemSpeechRequest) {
        let utterance = AVSpeechUtterance(string: request.text)
        if !request.voiceIdentifier.isEmpty {
            utterance.voice = AVSpeechSynthesisVoice(identifier: request.voiceIdentifier)
        }
        if utterance.voice == nil {
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        }
        utterance.rate = request.rate
        utterance.pitchMultiplier = request.pitch
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0
        requestIDs[ObjectIdentifier(utterance)] = request.id
        synthesizer.speak(utterance)
    }

    func pause() {
        synthesizer.pauseSpeaking(at: .immediate)
    }

    func resume() {
        synthesizer.continueSpeaking()
    }

    func stop() {
        requestIDs.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
    }
}

extension AVSystemSpeechOutput: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didStart utterance: AVSpeechUtterance
    ) {
        delegateEvents.send(.started(utteranceID: ObjectIdentifier(utterance)))
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        delegateEvents.send(.rangeChanged(
            utteranceID: ObjectIdentifier(utterance),
            range: characterRange
        ))
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        delegateEvents.send(.finished(utteranceID: ObjectIdentifier(utterance)))
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        delegateEvents.send(.cancelled(utteranceID: ObjectIdentifier(utterance)))
    }

    private func handle(_ event: AVSystemSpeechDelegateEvent) {
        switch event {
        case .started(let utteranceID):
            guard let requestID = requestIDs[utteranceID] else { return }
            onEvent?(.started(requestID: requestID))

        case .rangeChanged(let utteranceID, let range):
            guard let requestID = requestIDs[utteranceID] else { return }
            onEvent?(.rangeChanged(requestID: requestID, range: range))

        case .finished(let utteranceID):
            guard let requestID = requestIDs.removeValue(forKey: utteranceID) else { return }
            onEvent?(.finished(requestID: requestID))

        case .cancelled(let utteranceID):
            guard let requestID = requestIDs.removeValue(forKey: utteranceID) else { return }
            onEvent?(.cancelled(requestID: requestID))
        }
    }
}

nonisolated private enum AVSystemSpeechDelegateEvent: Sendable {
    case started(utteranceID: ObjectIdentifier)
    case rangeChanged(utteranceID: ObjectIdentifier, range: NSRange)
    case finished(utteranceID: ObjectIdentifier)
    case cancelled(utteranceID: ObjectIdentifier)
}
