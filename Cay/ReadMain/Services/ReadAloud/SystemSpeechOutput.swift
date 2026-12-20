import Foundation

nonisolated struct SystemSpeechRequest: Equatable, Sendable {
    let id: UUID
    let text: String
    let voiceIdentifier: String
    let rate: Float
    let pitch: Float
}

nonisolated enum SystemSpeechOutputEvent: Equatable, Sendable {
    case started(requestID: UUID)
    case rangeChanged(requestID: UUID, range: NSRange)
    case finished(requestID: UUID)
    case cancelled(requestID: UUID)
}

@MainActor
protocol SystemSpeechOutput: AnyObject {
    var onEvent: ((SystemSpeechOutputEvent) -> Void)? { get set }

    func enqueue(_ request: SystemSpeechRequest)
    func pause()
    func resume()
    func stop()
}
