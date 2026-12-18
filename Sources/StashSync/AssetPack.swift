import Foundation
import CryptoKit

/// One record describes a complete revision. Large files are separate CKAsset chunks;
/// changing the record atomically replaces its manifest and the associated assets.
struct AssetPack {
    struct Manifest: Codable {
        struct File: Codable {
            let name: String
            let size: Int
            let pieces: Int
            let digest: Data
        }
        let inline: Data?
        let files: [File]
    }

    let manifest: Manifest
    let urls: [URL]

    private static func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 128 &&
            name.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) ||
                (65...90).contains($0) || [45, 46, 95].contains($0) }
    }

    static func attributes(_ url: URL, name: String) throws -> (size: Int, modified: Double) {
        guard valid(name), url.isFileURL else { throw SyncError.invalid }
        // Foundation may cache the previous file's metadata on a URL after an
        // atomic replacement. Recheck the path each time, including symlinks.
        var file = url
        file.removeAllCachedResourceValues()
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, let date = values.contentModificationDate else { throw SyncError.invalid }
        return (size, date.timeIntervalSinceReferenceDate)
    }

    static func pack(_ item: SyncItem, at staging: URL, matching fingerprint: Data? = nil,
                     chunkSize: Int = 32 * 1_024 * 1_024) throws -> AssetPack {
        var descriptors = [Manifest.File]()
        var pieces = [URL]()
        var inputs = item.files
        let inline = item.data.count <= 128 * 1024
        guard chunkSize > 0, inputs["metadata"] == nil else { throw SyncError.invalid }
        // Upload batches wait behind earlier transfers. An editor can replace
        // a revision while queued, or replace the first file as we pack the last.
        if let fingerprint, try item.fingerprint() != fingerprint { throw SyncError.conflict }
        if !inline {
            let url = staging.appendingPathComponent(UUID().uuidString)
            try item.data.write(to: url)
            inputs["metadata"] = url
        }
        for (name, url) in inputs.sorted(by: { $0.key < $1.key }) {
            let expected = try attributes(url, name: name)
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            var size = 0
            let start = pieces.count
            while let chunk = try file.read(upToCount: chunkSize), !chunk.isEmpty {
                try Task.checkCancellation()
                hash.update(data: chunk)
                let path = staging.appendingPathComponent(UUID().uuidString)
                try chunk.write(to: path)
                pieces.append(path)
                size += chunk.count
            }
            guard size == expected.size, try attributes(url, name: name) == expected else { throw SyncError.conflict }
            descriptors.append(.init(name: name, size: size, pieces: pieces.count - start,
                                     digest: Data(hash.finalize())))
        }
        if let fingerprint, try item.fingerprint() != fingerprint { throw SyncError.conflict }
        return AssetPack(manifest: Manifest(inline: inline ? item.data : nil, files: descriptors), urls: pieces)
    }

    func unpack(_ key: SyncKey, at staging: URL) throws -> SyncItem {
        var files = [String: URL]()
        var offset = 0
        var data = manifest.inline
        for file in manifest.files {
            guard Self.valid(file.name), files[file.name] == nil, file.pieces >= 0, file.size >= 0,
                  file.pieces <= urls.count - offset else { throw SyncError.invalid }
            let output = staging.appendingPathComponent(UUID().uuidString)
            guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw SyncError.invalid }
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            var hash = SHA256()
            var size = 0
            for piece in urls[offset..<(offset + file.pieces)] {
                try Task.checkCancellation()
                let input = try FileHandle(forReadingFrom: piece)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
                    hash.update(data: chunk)
                    try handle.write(contentsOf: chunk)
                    size += chunk.count
                }
            }
            guard size == file.size, Data(hash.finalize()) == file.digest else { throw SyncError.invalid }
            offset += file.pieces
            if file.name == "metadata" {
                guard data == nil else { throw SyncError.invalid }
                data = try Data(contentsOf: output)
            } else { files[file.name] = output }
        }
        guard let data, offset == urls.count else { throw SyncError.invalid }
        return SyncItem(id: key.id, kind: key.kind, data: data, files: files)
    }
}
