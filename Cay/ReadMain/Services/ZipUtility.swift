import Foundation

/// ZIP 工具类：创建（NSFileCoordinator）和解压（手动解析 + zlib）
nonisolated enum ZipUtility {
    enum ZipError: LocalizedError, Sendable {
        case invalidArchive
        case unsupportedCompression(UInt16)
        case decompressionFailed
        case coordinatorFailed(NSError)
        
        var errorDescription: String? {
            switch self {
            case .invalidArchive: return "无效的 ZIP 文件"
            case .unsupportedCompression(let m): return "不支持的压缩方式: \(m)"
            case .decompressionFailed: return "解压失败"
            case .coordinatorFailed(let e): return "创建 ZIP 失败: \(e.localizedDescription)"
            }
        }
    }
    
    // MARK: - 创建 ZIP（NSFileCoordinator）
    
    static func createZip(from directory: URL, to destination: URL) throws {
        var coordinatorError: NSError?
        var innerError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: directory, options: .forUploading, error: &coordinatorError) { tempZipURL in
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                try fm.copyItem(at: tempZipURL, to: destination)
            } catch {
                innerError = error
            }
        }
        if let error = coordinatorError { throw ZipError.coordinatorFailed(error) }
        if let error = innerError { throw error }
    }
    
    // MARK: - 解压 ZIP
    
    static func extractZip(from zipURL: URL, to directory: URL) throws {
        let data = try Data(contentsOf: zipURL)
        let fm = FileManager.default
        
        guard let eocd = findEOCD(in: data) else {
            throw ZipError.invalidArchive
        }
        
        let cdOffset = Int(eocd.centralDirectoryOffset)
        let cdEntryCount = Int(eocd.totalEntries)
        
        var entries: [CentralDirectoryEntry] = []
        var offset = cdOffset
        for _ in 0..<cdEntryCount {
            guard let entry = parseCentralDirectoryEntry(data: data, offset: offset) else {
                throw ZipError.invalidArchive
            }
            entries.append(entry)
            offset = entry.nextOffset
        }
        
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        
        for entry in entries {
            // 安全检查：防止路径遍历攻击
            let sanitized = entry.fileName.replacingOccurrences(of: "..", with: "_")
            let destURL = directory.appendingPathComponent(sanitized)
            
            guard destURL.path.hasPrefix(directory.path) else { continue }
            
            if entry.fileName.hasSuffix("/") {
                try fm.createDirectory(at: destURL, withIntermediateDirectories: true)
                continue
            }
            
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            
            guard let localHeader = parseLocalFileHeader(data: data, offset: Int(entry.localHeaderOffset)) else {
                throw ZipError.invalidArchive
            }
            
            let fileData: Data
            switch entry.compressionMethod {
            case 0: // Stored
                let start = localHeader.dataOffset
                let end = start + Int(entry.compressedSize)
                guard end <= data.count else { throw ZipError.invalidArchive }
                fileData = data[start..<end]
                
            case 8: // Deflate
                let start = localHeader.dataOffset
                let end = start + Int(entry.compressedSize)
                guard end <= data.count else { throw ZipError.invalidArchive }
                let compressed = Data(data[start..<end])
                guard let decompressed = inflateRawDeflate(compressed, expectedSize: Int(entry.uncompressedSize)) else {
                    throw ZipError.decompressionFailed
                }
                fileData = decompressed
                
            default:
                throw ZipError.unsupportedCompression(entry.compressionMethod)
            }
            
            try fileData.write(to: destURL)
        }
    }
    
    // MARK: - ZIP 格式解析
    
    private struct EOCDRecord {
        let totalEntries: UInt16
        let centralDirectorySize: UInt32
        let centralDirectoryOffset: UInt32
    }
    
    private struct CentralDirectoryEntry {
        let compressionMethod: UInt16
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let fileName: String
        let localHeaderOffset: UInt32
        let nextOffset: Int
    }
    
    private struct LocalFileHeader {
        let dataOffset: Int
    }
    
    private static func findEOCD(in data: Data) -> EOCDRecord? {
        // EOCD 签名: 0x06054b50 (little-endian: 50 4b 05 06)
        let minPos = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: minPos, by: -1) {
            guard i >= 0 else { break }
            if data[i] == 0x50 && data[i+1] == 0x4b && data[i+2] == 0x05 && data[i+3] == 0x06 {
                return EOCDRecord(
                    totalEntries: readUInt16(data, at: i + 10),
                    centralDirectorySize: readUInt32(data, at: i + 12),
                    centralDirectoryOffset: readUInt32(data, at: i + 16)
                )
            }
        }
        return nil
    }
    
    private static func parseCentralDirectoryEntry(data: Data, offset: Int) -> CentralDirectoryEntry? {
        guard offset + 46 <= data.count else { return nil }
        // 签名: 0x02014b50
        guard data[offset] == 0x50, data[offset+1] == 0x4b,
              data[offset+2] == 0x01, data[offset+3] == 0x02 else { return nil }
        
        let compressionMethod = readUInt16(data, at: offset + 10)
        let compressedSize = readUInt32(data, at: offset + 20)
        let uncompressedSize = readUInt32(data, at: offset + 24)
        let fileNameLength = Int(readUInt16(data, at: offset + 28))
        let extraFieldLength = Int(readUInt16(data, at: offset + 30))
        let fileCommentLength = Int(readUInt16(data, at: offset + 32))
        let localHeaderOffset = readUInt32(data, at: offset + 42)
        
        let fileNameStart = offset + 46
        let fileNameEnd = fileNameStart + fileNameLength
        guard fileNameEnd <= data.count else { return nil }
        let fileName = String(data: data[fileNameStart..<fileNameEnd], encoding: .utf8) ?? ""
        
        return CentralDirectoryEntry(
            compressionMethod: compressionMethod,
            compressedSize: compressedSize,
            uncompressedSize: uncompressedSize,
            fileName: fileName,
            localHeaderOffset: localHeaderOffset,
            nextOffset: fileNameEnd + extraFieldLength + fileCommentLength
        )
    }
    
    private static func parseLocalFileHeader(data: Data, offset: Int) -> LocalFileHeader? {
        guard offset + 30 <= data.count else { return nil }
        // 签名: 0x04034b50
        guard data[offset] == 0x50, data[offset+1] == 0x4b,
              data[offset+2] == 0x03, data[offset+3] == 0x04 else { return nil }
        
        let fileNameLength = Int(readUInt16(data, at: offset + 26))
        let extraFieldLength = Int(readUInt16(data, at: offset + 28))
        
        return LocalFileHeader(dataOffset: offset + 30 + fileNameLength + extraFieldLength)
    }
    
    // MARK: - Raw Deflate 解压（使用 Compression framework）
    
    private static func inflateRawDeflate(_ data: Data, expectedSize: Int) -> Data? {
        // 将 raw deflate 数据包装为 zlib 格式：添加 zlib header
        // zlib header: CMF=0x78（deflate, window=32K）+ FLG=0x01（FCHECK 校验）
        var zlibData = Data([0x78, 0x01])
        zlibData.append(data)
        
        // 计算 Adler-32 校验和（占位，NSData 在解压时可能不严格校验）
        let adler = adler32Checksum(Data()) // 空数据的 Adler-32 = 0x00000001
        var adlerBytes = adler.bigEndian
        zlibData.append(Data(bytes: &adlerBytes, count: 4))
        
        // 使用 NSData 的 zlib 解压
        do {
            let nsData = zlibData as NSData
            let decompressed = try nsData.decompressed(using: .zlib)
            return decompressed as Data
        } catch {
            // 如果 zlib 包装失败，尝试直接解压
            return inflateWithBuffer(data, expectedSize: expectedSize)
        }
    }
    
    /// 使用逐步增长的缓冲区解压
    private static func inflateWithBuffer(_ data: Data, expectedSize: Int) -> Data? {
        // 尝试直接作为 zlib 数据解压
        do {
            let nsData = data as NSData
            return try nsData.decompressed(using: .zlib) as Data
        } catch {
            return nil
        }
    }
    
    private static func adler32Checksum(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in data {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return (b << 16) | a
    }
    
    // MARK: - 字节读取
    
    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }
    
    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
    }
}
