import Testing

@testable import PhotoNestCore

@Suite("分片计划")
struct ChunkPlanTests {
    static let mb: Int64 = 1024 * 1024

    /// 与服务端 UploadFile.total_chunks = max(1, ceil(size / chunk_size)) 一致
    @Test(
        "分片数",
        arguments: [
            (1, 1), (8 * mb - 1, 1), (8 * mb, 1), (8 * mb + 1, 2), (24 * mb, 3), (50 * 1024 * mb, 6400),
        ] as [(Int64, Int)])
    func totalChunks(size: Int64, expected: Int) {
        #expect(ChunkPlan(fileSize: size, chunkSize: 8 * Self.mb).totalChunks == expected)
    }

    @Test("各分片首尾相接，最后一片是余下的字节")
    func chunksCoverFile() {
        let plan = ChunkPlan(fileSize: 20 * Self.mb + 5, chunkSize: 8 * Self.mb)
        let chunks = plan.missingChunks()
        #expect(chunks.map(\.length) == [8 * Self.mb, 8 * Self.mb, 4 * Self.mb + 5])
        #expect(chunks.map(\.offset) == [0, 8 * Self.mb, 16 * Self.mb])
        #expect(chunks.map(\.length).reduce(0, +) == plan.fileSize)
    }

    @Test("续传时只返回服务端还没收到的分片")
    func resume() {
        let plan = ChunkPlan(fileSize: 40 * Self.mb, chunkSize: 8 * Self.mb)
        #expect(plan.missingChunks(received: [0, 2, 3]).map(\.index) == [1, 4])
        #expect(plan.missingChunks(received: 0..<5).isEmpty)
        // 服务端返回的序号顺序不定、可能重复
        #expect(plan.missingChunks(received: [4, 1, 1]).map(\.index) == [0, 2, 3])
    }

    @Test("小文件一次传完")
    func smallFile() {
        let chunks = ChunkPlan(fileSize: 1234, chunkSize: 8 * Self.mb).missingChunks()
        #expect(chunks == [ChunkPlan.Chunk(index: 0, offset: 0, length: 1234)])
    }
}
