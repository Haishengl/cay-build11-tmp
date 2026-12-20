import Foundation

nonisolated struct ReadAloudEventChannel<Event: Sendable>: Sendable {
    let stream: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation

    init() {
        let pair = AsyncStream.makeStream(of: Event.self)
        stream = pair.stream
        continuation = pair.continuation
    }

    func send(_ event: Event) {
        continuation.yield(event)
    }

    func finish() {
        continuation.finish()
    }
}
