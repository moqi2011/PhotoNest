import Foundation
import Testing

@testable import PhotoNestBackup

@Suite("进行中的上传会话")
struct UploadBookTests {
    let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("UploadBookTests-\(UUID().uuidString)/uploads.json")

    @Test("分片全部完成后才可以提交，重新打开后状态还在")
    func progressPersists() async {
        let book = UploadBook(fileURL: file)
        await book.add(
            PendingUpload(
                id: "u1", label: "IMG_0001.HEIC", totalChunks: ["original": 2, "live_video": 1],
                startedAt: Date()))

        let first = await book.markDone(ChunkTag(uploadID: "u1", role: "original", index: 0, fileName: "a"))
        #expect(first?.isReadyToComplete == false)
        // 同一分片重复完成（重传）不重复计数
        _ = await book.markDone(ChunkTag(uploadID: "u1", role: "original", index: 0, fileName: "a"))
        _ = await book.markDone(ChunkTag(uploadID: "u1", role: "live_video", index: 0, fileName: "b"))
        #expect(await book.upload("u1").map { $0.progress.done } == 2)

        let reopened = UploadBook(fileURL: file)
        let last = await reopened.markDone(ChunkTag(uploadID: "u1", role: "original", index: 1, fileName: "c"))
        #expect(last?.isReadyToComplete == true)
        #expect(last.map { $0.progress.done } == 3)
        #expect(await reopened.markDone(ChunkTag(uploadID: "gone", role: "original", index: 0, fileName: "d")) == nil)
    }

    @Test("任务标记可以编码进 taskDescription 再解析回来")
    func tagRoundTrip() {
        let tag = ChunkTag(uploadID: "u1", role: "original", index: 4, fileName: "u1.original.4", attempt: 2)
        #expect(ChunkTag(encoded: tag.encoded) == tag)
        #expect(ChunkTag(encoded: "garbage") == nil)
        #expect(ChunkTag(encoded: nil) == nil)
    }
}
