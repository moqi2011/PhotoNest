import Foundation

/// 把文件按 `ChunkPlan` 切成一个个分片文件。
///
/// 后台 URLSession 只能"从文件上传"，不能指定文件中的一段，所以每个分片要先写成单独的文件。
public enum ChunkFiles {
    /// 写出 `chunks` 中的分片，返回与之对应的文件（`directory/<prefix>.<序号>`）。
    public static func write(
        source: URL, plan: ChunkPlan, chunks: [ChunkPlan.Chunk], to directory: URL, prefix: String
    ) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let bufferSize = 1 << 20
        var urls: [URL] = []
        for chunk in chunks {
            precondition(chunk.offset + chunk.length <= plan.fileSize)
            let url = directory.appendingPathComponent("\(prefix).\(chunk.index)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            try input.seek(toOffset: UInt64(chunk.offset))
            var remaining = Int(chunk.length)
            while remaining > 0 {
                guard let data = try input.read(upToCount: min(bufferSize, remaining)), !data.isEmpty
                else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: source.path]) }
                try output.write(contentsOf: data)
                remaining -= data.count
            }
            urls.append(url)
        }
        return urls
    }
}
