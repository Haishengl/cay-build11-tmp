@preconcurrency import AVFoundation
import Foundation

nonisolated final class ReadAloudAudioBuffer: @unchecked Sendable {
    let value: AVAudioPCMBuffer

    init(_ value: AVAudioPCMBuffer) {
        self.value = value
    }
}

nonisolated final class ReadAloudAudioFormat: @unchecked Sendable {
    let value: AVAudioFormat

    init(_ value: AVAudioFormat) {
        self.value = value
    }
}

nonisolated struct ReadAloudAudioSlice: Sendable {
    let buffer: ReadAloudAudioBuffer
    let anchor: ReadAloudAnchor
}

nonisolated protocol HttpTtsAudioDecoding: Sendable {
    func decode(_ data: Data, targetFormat: ReadAloudAudioFormat?) async throws -> ReadAloudAudioBuffer
    func slices(
        of buffer: ReadAloudAudioBuffer,
        anchors: [ReadAloudAnchor],
        textUTF16Length: Int,
        tailTrimMilliseconds: Int
    ) throws -> [ReadAloudAudioSlice]
}

nonisolated struct DefaultHttpTtsAudioDecoder: HttpTtsAudioDecoding {
    func decode(_ data: Data, targetFormat: ReadAloudAudioFormat?) async throws -> ReadAloudAudioBuffer {
        try await HttpTtsAudioDecoder.decode(data, targetFormat: targetFormat?.value)
    }

    func slices(
        of buffer: ReadAloudAudioBuffer,
        anchors: [ReadAloudAnchor],
        textUTF16Length: Int,
        tailTrimMilliseconds: Int
    ) throws -> [ReadAloudAudioSlice] {
        let sortedAnchors = anchors.sorted { $0.startUTF16Offset < $1.startUTF16Offset }
        let buffers = try HttpTtsAudioDecoder.slices(
            of: buffer.value,
            anchors: sortedAnchors,
            textUTF16Length: textUTF16Length,
            tailTrimMilliseconds: tailTrimMilliseconds
        )
        return zip(buffers, sortedAnchors).map { buffer, anchor in
            ReadAloudAudioSlice(buffer: buffer, anchor: anchor)
        }
    }
}

nonisolated enum HttpTtsAudioDecoder {
    static func decode(_ data: Data, targetFormat: AVAudioFormat?) async throws -> ReadAloudAudioBuffer {
        try await BlockingIOExecutor.run {
            try Task.checkCancellation()
            let ext = AudioCacheService.sniffAudioFileExtension(data: data)
            let temporaryURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(ext)
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            try data.write(to: temporaryURL, options: .atomic)

            let file = try AVAudioFile(forReading: temporaryURL)
            let sourceFormat = file.processingFormat
            let outputFormat = targetFormat ?? AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sourceFormat.sampleRate,
                channels: 1,
                interleaved: false
            )!

            // Loop `file.read(into:)` until EOF because compressed formats (MP3/AAC) may report
            // approximate `file.length` or return short reads per call.
            let chunkFrames: AVAudioFrameCount = 16_384
            var sourceChunks: [AVAudioPCMBuffer] = []
            var totalSourceFrames: AVAudioFrameCount = 0
            while true {
                try Task.checkCancellation()
                guard let chunk = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: chunkFrames) else {
                    throw HttpTtsAudioDecodingError.bufferAllocation
                }
                do {
                    try file.read(into: chunk)
                } catch {
                    if totalSourceFrames > 0 { break }
                    throw error
                }
                if chunk.frameLength == 0 { break }
                totalSourceFrames += chunk.frameLength
                sourceChunks.append(chunk)
            }
            guard totalSourceFrames > 0 else {
                throw HttpTtsAudioDecodingError.emptyBuffer
            }
            let sourceBuffer = try concatenateBuffers(sourceChunks, format: sourceFormat, totalFrames: totalSourceFrames)

            if sourceFormat.sampleRate == outputFormat.sampleRate,
               sourceFormat.channelCount == outputFormat.channelCount,
               sourceFormat.commonFormat == outputFormat.commonFormat {
                return ReadAloudAudioBuffer(sourceBuffer)
            }

            guard let converter = AVAudioConverter(from: sourceFormat, to: outputFormat) else {
                throw HttpTtsAudioDecodingError.converterCreation
            }
            let ratio = outputFormat.sampleRate / sourceFormat.sampleRate
            let estimatedCapacity = max(AVAudioFrameCount(1024), AVAudioFrameCount(ceil(Double(totalSourceFrames) * ratio)) + 1024)
            let outputChunkCapacity = min(estimatedCapacity, AVAudioFrameCount(65_536))

            // Loop `converter.convert` and drain until `.endOfStream` so tail frames are never truncated.
            let supplied = LockedState(false)
            var convertedChunks: [AVAudioPCMBuffer] = []
            var totalConvertedFrames: AVAudioFrameCount = 0
            while true {
                try Task.checkCancellation()
                guard let outChunk = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputChunkCapacity) else {
                    throw HttpTtsAudioDecodingError.bufferAllocation
                }
                var conversionError: NSError?
                let status = converter.convert(to: outChunk, error: &conversionError) { _, inputStatus in
                    let alreadySupplied = supplied.withValue { value in
                        defer { value = true }
                        return value
                    }
                    if alreadySupplied {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    inputStatus.pointee = .haveData
                    return sourceBuffer
                }
                if let conversionError { throw conversionError }
                if outChunk.frameLength > 0 {
                    totalConvertedFrames += outChunk.frameLength
                    convertedChunks.append(outChunk)
                }
                switch status {
                case .endOfStream, .error:
                    break
                case .inputRanDry:
                    if outChunk.frameLength == 0 { break }
                    continue
                case .haveData:
                    if outChunk.frameLength == 0 { break }
                    continue
                @unknown default:
                    break
                }
                break
            }
            guard totalConvertedFrames > 0 else {
                throw HttpTtsAudioDecodingError.emptyBuffer
            }
            let finalOutput = try concatenateBuffers(convertedChunks, format: outputFormat, totalFrames: totalConvertedFrames)
            return ReadAloudAudioBuffer(finalOutput)
        }
    }

    private static func concatenateBuffers(
        _ chunks: [AVAudioPCMBuffer],
        format: AVAudioFormat,
        totalFrames: AVAudioFrameCount
    ) throws -> AVAudioPCMBuffer {
        if chunks.count == 1, let single = chunks.first {
            return single
        }
        guard let merged = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            throw HttpTtsAudioDecodingError.bufferAllocation
        }
        merged.frameLength = totalFrames
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return merged }
        let destBuffers = UnsafeMutableAudioBufferListPointer(merged.mutableAudioBufferList)
        var offsetFrames = 0
        for chunk in chunks {
            let count = Int(chunk.frameLength)
            guard count > 0 else { continue }
            let srcBuffers = UnsafeMutableAudioBufferListPointer(chunk.mutableAudioBufferList)
            for idx in 0..<min(srcBuffers.count, destBuffers.count) {
                guard let srcData = srcBuffers[idx].mData,
                      let dstData = destBuffers[idx].mData else { continue }
                memcpy(
                    dstData.advanced(by: offsetFrames * bytesPerFrame),
                    srcData,
                    count * bytesPerFrame
                )
            }
            offsetFrames += count
        }
        return merged
    }

    static func slices(
        of buffer: AVAudioPCMBuffer,
        anchors: [ReadAloudAnchor],
        textUTF16Length: Int,
        tailTrimMilliseconds: Int
    ) throws -> [ReadAloudAudioBuffer] {
        let sortedAnchors = anchors.sorted { $0.startUTF16Offset < $1.startUTF16Offset }
        guard !sortedAnchors.isEmpty else { return [ReadAloudAudioBuffer(buffer)] }

        let totalFrames = Int(buffer.frameLength)
        guard totalFrames > 0 else { throw HttpTtsAudioDecodingError.emptyBuffer }
        let textLength = max(1, textUTF16Length)
        return try sortedAnchors.indices.map { index in
            let startOffset = sortedAnchors[index].startUTF16Offset
            let endOffset = index + 1 < sortedAnchors.count
                ? sortedAnchors[index + 1].startUTF16Offset
                : textLength
            let startFrame = min(totalFrames - 1, max(0, totalFrames * startOffset / textLength))
            var endFrame = min(totalFrames, max(startFrame + 1, totalFrames * endOffset / textLength))
            if index == sortedAnchors.indices.last, tailTrimMilliseconds > 0 {
                let trimFrames = Int(buffer.format.sampleRate * Double(tailTrimMilliseconds) / 1_000)
                endFrame = max(startFrame + 1, endFrame - trimFrames)
            }
            let frameCount = max(1, endFrame - startFrame)
            guard let slice = AVAudioPCMBuffer(
                pcmFormat: buffer.format,
                frameCapacity: AVAudioFrameCount(frameCount)
            ) else {
                throw HttpTtsAudioDecodingError.bufferAllocation
            }
            slice.frameLength = AVAudioFrameCount(frameCount)
            copyFrames(
                from: buffer,
                sourceOffset: startFrame,
                to: slice,
                frameCount: frameCount
            )
            return ReadAloudAudioBuffer(slice)
        }
    }

    private static func copyFrames(
        from source: AVAudioPCMBuffer,
        sourceOffset: Int,
        to destination: AVAudioPCMBuffer,
        frameCount: Int
    ) {
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return }
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(destination.mutableAudioBufferList)
        for index in 0..<min(sourceBuffers.count, destinationBuffers.count) {
            guard let sourceData = sourceBuffers[index].mData,
                  let destinationData = destinationBuffers[index].mData else { continue }
            memcpy(
                destinationData,
                sourceData.advanced(by: sourceOffset * bytesPerFrame),
                frameCount * bytesPerFrame
            )
        }
    }
}

nonisolated enum HttpTtsAudioDecodingError: LocalizedError {
    case bufferAllocation
    case converterCreation
    case emptyBuffer

    var errorDescription: String? {
        switch self {
        case .bufferAllocation:
            "无法创建在线朗读音频缓冲区"
        case .converterCreation:
            "在线朗读音频格式不受支持"
        case .emptyBuffer:
            "在线朗读音频为空"
        }
    }
}
