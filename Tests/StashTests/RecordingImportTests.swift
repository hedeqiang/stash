import AppKit
import AVFoundation
import SQLite3
import Testing
@testable import Stash

@MainActor
struct RecordingImportTests {
    // A real, short MP4 with no display, microphone or camera input.
    private func writeMovie(_ file: URL) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(frames.pixelBufferPool)
        for frame in 0..<2 {
            var raw: CVPixelBuffer?
            try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess)
            let buffer = try #require(raw)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 120 + 30 * Int32(frame), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            for _ in 0..<500 where !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(10)) }
            try #require(input.isReadyForMoreMediaData)
            try #require(frames.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 2)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    @Test func failedRecordingImportKeepsBorrowedMovieForRetry() async throws {
        _ = NSApplication.shared
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = App()
        app.demo = true
        let store = try History(root: root.appendingPathComponent("History"))
        app.store = store
        app.model = Browser(store)
        var notices = [String]()
        app.panels.notificationHandler = { notices.append($0) }
        let input = root.appendingPathComponent("Export.mp4")
        try await writeMovie(input)
        let original = try Data(contentsOf: input)
        var db: OpaquePointer?
        try #require(sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let block = "CREATE TRIGGER refuse_clip BEFORE INSERT ON entries BEGIN SELECT RAISE(ABORT, 'test'); END"
        try #require(sqlite3_exec(db, block, nil, nil, nil) == SQLITE_OK)
        await #expect(throws: StorageError.self) { try await app.receiveMovie(input, source: "Demo") }
        #expect(try Data(contentsOf: input) == original)
        #expect(try store.list().isEmpty)
        #expect(notices.isEmpty)
        try #require(sqlite3_exec(db, "DROP TRIGGER refuse_clip", nil, nil, nil) == SQLITE_OK)
        try await app.receiveMovie(input, source: "Demo")
        let saved = try #require(app.model.selected)
        #expect(saved.kind == .recording && saved.source == "Demo")
        #expect(try store.list().map(\.id) == [saved.id])
        #expect(notices.count == 1)
        #expect(try Data(contentsOf: input) == original)
        try FileManager.default.removeItem(at: input)
        #expect(try Data(contentsOf: store.url(saved)) == original)
        #expect(Bitmap.load(store.url(saved, "thumb.png")) != nil)
    }
}
