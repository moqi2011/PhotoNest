import Foundation
import Testing

@testable import PhotoNestCore

@Suite("分片文件与诊断日志")
struct ChunkFilesTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ChunkFilesTests-\(UUID().uuidString)")

    @Test("按计划切出的分片拼起来与原文件相同")
    func splitAndJoin() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("source.bin")
        let bytes = Data((0..<2_500_003).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: source)
        let plan = ChunkPlan(fileSize: Int64(bytes.count), chunkSize: 1_000_000)

        let urls = try ChunkFiles.write(
            source: source, plan: plan, chunks: plan.missingChunks(), to: directory.appendingPathComponent("chunks"),
            prefix: "u1.original")

        #expect(urls.map(\.lastPathComponent) == ["u1.original.0", "u1.original.1", "u1.original.2"])
        let sizes = try urls.map { try Data(contentsOf: $0).count }
        #expect(sizes == [1_000_000, 1_000_000, 500_003])
        #expect(try urls.reduce(Data()) { $0 + (try Data(contentsOf: $1)) } == bytes)

        // 续传只写缺的分片
        let resumed = try ChunkFiles.write(
            source: source, plan: plan, chunks: plan.missingChunks(received: [0, 2]),
            to: directory.appendingPathComponent("again"), prefix: "u1.original")
        #expect(resumed.map(\.lastPathComponent) == ["u1.original.1"])
        #expect(try Data(contentsOf: resumed[0]) == bytes[1_000_000..<2_000_000])
    }

    @Test("日志超过上限时只保留后面的完整行")
    func logRotates() async {
        let log = EventLog(fileURL: directory.appendingPathComponent("log.txt"), maxBytes: 400)
        for index in 0..<40 { await log.write("第 \(index) 条") }
        let lines = await log.contents().split(separator: "\n")

        #expect(lines.last?.hasSuffix("第 39 条") == true)
        #expect(lines.count < 40)
        #expect(lines.allSatisfy { $0.contains("条") })
    }
}
