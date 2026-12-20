import Foundation

@MainActor
protocol HttpTtsAudioOutput: AnyObject {
    var format: ReadAloudAudioFormat? { get }

    func prepare(format: ReadAloudAudioFormat) throws
    func schedule(
        _ buffer: ReadAloudAudioBuffer,
        completion: @escaping @MainActor @Sendable () -> Void
    )
    func play() throws
    func pause()
    func stop()
}
