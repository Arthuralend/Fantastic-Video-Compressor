import Foundation

enum Prefs {
    // Defaults follow HandBrake's "H.265 Apple VideoToolbox" presets: constant quality ~65, AAC 160 kbps.
    static let vUseQualityKey = "videoUseQuality", vQualityKey = "videoQuality", vBitrateKey = "videoBitrate"
    static let vMaxHeightKey = "videoMaxHeight", aAACKey = "audioAAC", aKbpsKey = "audioKbps"
    static let vMetaKey = "videoKeepMetadata"

    static func int(_ k: String, _ d: Int) -> Int {
        UserDefaults.standard.object(forKey: k) == nil ? d : UserDefaults.standard.integer(forKey: k)
    }
    static func bool(_ k: String, _ d: Bool) -> Bool {
        UserDefaults.standard.object(forKey: k) == nil ? d : UserDefaults.standard.bool(forKey: k)
    }

    private static func gradeForExport() -> ColorGrade? {
        let g = ColorGrade.load()
        return (g.applyToExport && !g.isIdentity) ? g : nil
    }

    static var video: VideoSettings {
        VideoSettings(useQuality: bool(vUseQualityKey, true),
                      quality: int(vQualityKey, 65),
                      bitrateKbps: int(vBitrateKey, 5000),
                      maxHeight: int(vMaxHeightKey, 0),
                      audioAAC: bool(aAACKey, true),
                      audioKbps: int(aKbpsKey, 160),
                      keepMetadata: bool(vMetaKey, true),
                      grade: gradeForExport())
    }
}

enum Outcome {
    case compressed(before: Int, after: Int)
    case skipped(String)
}

struct CompressError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum Compressor {
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]

    static func isVideo(_ url: URL) -> Bool { videoExtensions.contains(url.pathExtension.lowercased()) }

    /// Re-encodes `url` to H.265 in place. The original goes to the Trash, the new file takes its path.
    static func process(_ url: URL,
                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Outcome {
        guard isVideo(url) else { return .skipped("Unsupported format") }
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let before = (attrs[.size] as? Int) ?? 0

        // Write next to the original (same volume) when possible: videos are big.
        let dir = fm.isWritableFile(atPath: url.deletingLastPathComponent().path)
            ? url.deletingLastPathComponent() : fm.temporaryDirectory
        let tmp = dir
            .appendingPathComponent(".FantasticVideoCompressor-\(UUID().uuidString)")
            .appendingPathExtension(url.pathExtension.lowercased())
        defer { try? fm.removeItem(at: tmp) }

        try await VideoCompressor.compress(src: url, dst: tmp, settings: Prefs.video, progress: progress)

        let after = (try fm.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
        guard after > 0 else { throw CompressError(message: "Empty output") }
        guard after < before else { return .skipped("Already optimal") }

        // Keep the original timestamps (created / modified) and permissions.
        var keep: [FileAttributeKey: Any] = [:]
        for k in [FileAttributeKey.modificationDate, .creationDate, .posixPermissions] {
            if let v = attrs[k] { keep[k] = v }
        }
        try? fm.setAttributes(keep, ofItemAtPath: tmp.path)

        var trashed: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &trashed)
        do {
            try fm.moveItem(at: tmp, to: url)
        } catch {
            if let t = trashed as URL? { try? fm.moveItem(at: t, to: url) } // roll back
            throw error
        }
        try? fm.setAttributes(keep, ofItemAtPath: url.path)
        return .compressed(before: before, after: after)
    }

    /// Expands dropped files/folders into video files (recursive, skips hidden files).
    static func collect(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let en = fm.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey],
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = en?.nextObject() as? URL {
                    if isVideo(f), (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                        out.append(f)
                    }
                }
            } else if isVideo(u) {
                out.append(u)
            }
        }
        return out
    }
}
