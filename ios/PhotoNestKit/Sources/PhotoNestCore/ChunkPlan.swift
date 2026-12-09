/// 一个文件按服务端给出的 `chunk_size` 切成的分片（文档 03 第 2.5 节）。
///
/// 与服务端 `apps/uploads/models.py` 的 `UploadFile.total_chunks` / `chunk_length` 一致：
/// 分片数 = max(1, ⌈size / chunkSize⌉)，除最后一片外都是 `chunkSize` 字节。
public struct ChunkPlan: Sendable, Equatable {
    public let fileSize: Int64
    public let chunkSize: Int64

    public struct Chunk: Sendable, Equatable {
        public let index: Int
        /// 在文件中的起始字节
        public let offset: Int64
        public let length: Int64
    }

    public init(fileSize: Int64, chunkSize: Int64) {
        precondition(fileSize >= 1, "服务端要求文件至少 1 字节")
        precondition(chunkSize >= 1)
        self.fileSize = fileSize
        self.chunkSize = chunkSize
    }

    public var totalChunks: Int {
        Int(max(1, (fileSize + chunkSize - 1) / chunkSize))
    }

    public func chunk(_ index: Int) -> Chunk {
        precondition((0..<totalChunks).contains(index), "分片序号 \(index) 超出 0..<\(totalChunks)")
        let offset = Int64(index) * chunkSize
        return Chunk(index: index, offset: offset, length: min(chunkSize, fileSize - offset))
    }

    /// 还没上传的分片，按序号排列。`received` 是服务端返回的 `received_chunks`（续传时）。
    public func missingChunks(received: some Sequence<Int> = []) -> [Chunk] {
        let done = Set(received)
        return (0..<totalChunks).filter { !done.contains($0) }.map(chunk)
    }
}
