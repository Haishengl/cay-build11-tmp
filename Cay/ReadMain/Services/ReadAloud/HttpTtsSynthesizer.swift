import Foundation

nonisolated protocol HttpTtsSynthesizing: Sendable {
    func audioData(source: HttpTts, text: String, speechRate: Float) async throws -> Data
}

/// Pure-platform HttpTTS synthesizer: URL resolution, request execution, statusCode,
/// Content-Type regex validation, and rate limiting run directly in the Cay engine.
nonisolated struct HttpTtsSynthesizer: HttpTtsSynthesizing {
    init() {}

    func audioData(source: HttpTts, text: String, speechRate: Float) async throws -> Data {
        try Task.checkCancellation()
        let speed = Int((Double(speechRate) * 10.0).rounded())
        do {
            return try await CayTtsSynthesizer.synthesize(
                tts: source,
                speakText: text,
                speakSpeed: speed
            )
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw Self.mapEngineError(error)
        }
    }

    private static func mapEngineError(_ error: Error) -> Error {
        let msg = error.localizedDescription
        if let range = msg.range(of: "TTS_HTTP_STATUS:") {
            let tail = msg[range.upperBound...]
            let codeStr = tail.prefix { $0.isNumber }
            if let code = Int(codeStr) { return HttpTtsSynthesisError.httpStatus(code) }
        }
        if let range = msg.range(of: "TTS_INVALID_CONTENT_TYPE:") {
            return HttpTtsSynthesisError.invalidContentType(String(msg[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if msg.contains("TTS_EMPTY_AUDIO") {
            return HttpTtsSynthesisError.emptyResponse
        }
        return error
    }
}

nonisolated enum HttpTtsSynthesisError: LocalizedError {
    case invalidRequest
    case invalidResponse
    case httpStatus(Int)
    case invalidContentType(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidRequest: "在线朗读请求无效"
        case .invalidResponse: "在线朗读响应无效"
        case .httpStatus(let status): "在线朗读接口返回 HTTP \(status)"
        case .invalidContentType(let contentType): "在线朗读接口返回了非音频内容（\(contentType)）"
        case .emptyResponse: "在线朗读接口返回空音频"
        }
    }
}
