import Foundation
import CoreImage

enum Prefs {
    // Defaults follow HandBrake's "H.265 Apple VideoToolbox" presets: constant quality ~65, AAC 160 kbps.
    static let vUseQualityKey = "videoUseQuality", vQualityKey = "videoQuality", vBitrateKey = "videoBitrate"
    static let vMaxHeightKey = "videoMaxHeight", aAACKey = "audioAAC", aKbpsKey = "audioKbps"
    static let vMetaKey = "videoKeepMetadata", outReplaceKey = "outputReplaceOriginal"
    // Colour correction
    static let cExposureKey = "colorExposure", cContrastKey = "colorContrast", cHighlightsKey = "colorHighlights"
    static let cShadowsKey = "colorShadows", cSaturationKey = "colorSaturation", cVibranceKey = "colorVibrance"
    static let cTemperatureKey = "colorTemperature", cTintKey = "colorTint"
    static let cLUTKey = "colorLUT", cLUTIntensityKey = "colorLUTIntensity"
    static let parallelKey = "parallelJobs"
    static let cSaveVariantKey = "colorSaveVariant"   // graded result saved as "name 1", "name 2" …
    static let cLUTTo709Key = "colorLUTTo709", cAutoKey = "colorAuto", cAutoStrengthKey = "colorAutoStrength"
    static let cLogKey = "colorAppleLogMode"
    static let cLogEVKey = "colorAppleLogExposure"
    static let cLUT2Key = "colorLUT2", cLUT2IntensityKey = "colorLUT2Intensity" // old second slot (migrated)

    static let allKeys = [vUseQualityKey, vQualityKey, vBitrateKey, vMaxHeightKey, aAACKey, aKbpsKey, vMetaKey,
                          outReplaceKey, cExposureKey, cContrastKey, cHighlightsKey, cShadowsKey, cSaturationKey,
                          cVibranceKey, cTemperatureKey, cTintKey, cLUTKey, cLUTIntensityKey, cSaveVariantKey, parallelKey, cLUTTo709Key, cAutoKey, cAutoStrengthKey, cLogKey, cLogEVKey]

    static func int(_ k: String, _ d: Int) -> Int {
        UserDefaults.standard.object(forKey: k) == nil ? d : UserDefaults.standard.integer(forKey: k)
    }
    static func bool(_ k: String, _ d: Bool) -> Bool {
        UserDefaults.standard.object(forKey: k) == nil ? d : UserDefaults.standard.bool(forKey: k)
    }

    static func double(_ k: String, _ d: Double) -> Double {
        UserDefaults.standard.object(forKey: k) == nil ? d : UserDefaults.standard.double(forKey: k)
    }

    /// How many files are converted at the same time (1…6). Default: 2.
    static var parallelJobs: Int { min(max(int(parallelKey, 2), 1), 6) }

    static var replaceOriginal: Bool { bool(outReplaceKey, true) }

    static var color: ColorSettings {
        ColorSettings(exposure: double(cExposureKey, 0), contrast: double(cContrastKey, 0),
                      highlights: double(cHighlightsKey, 0), shadows: double(cShadowsKey, 0),
                      saturation: double(cSaturationKey, 0), vibrance: double(cVibranceKey, 0),
                      temperature: double(cTemperatureKey, 0), tint: double(cTintKey, 0),
                      lutName: UserDefaults.standard.string(forKey: cLUTKey) ?? "",
                      lutIntensity: double(cLUTIntensityKey, 100),
                      lutTo709: false,
                      autoEnabled: bool(cAutoKey, false),
                      autoStrength: double(cAutoStrengthKey, 85),
                      logMode: 0, // Apple Log is always detected from the file's tags
                      logExposure: double(cLogEVKey, -0.5))
    }

    /// Settings from the previous app name (Fantastic Video Compressor) are carried over once.
    static func migrateFromOldName() {
        let std = UserDefaults.standard
        guard !std.bool(forKey: "migratedFromCompressor") else { return }
        std.set(true, forKey: "migratedFromCompressor")
        guard let old = UserDefaults(suiteName: "com.arthuralend.FantasticVideoCompressor") else { return }
        for k in allKeys where std.object(forKey: k) == nil {
            if let v = old.object(forKey: k) { std.set(v, forKey: k) }
        }
    }

    /// Apple Log is now converted by the built-in Apple LUT: the old second LUT slot becomes the only
    /// LUT, and an Apple Log LUT left in the first slot is removed (it would convert twice).
    static func migrateLUTSlots() {
        let std = UserDefaults.standard
        guard !std.bool(forKey: "migratedLUTSlots") else { return }
        std.set(true, forKey: "migratedLUTSlots")
        if let second = std.string(forKey: cLUT2Key), !second.isEmpty {
            std.set(second, forKey: cLUTKey)
            std.set(std.object(forKey: cLUT2IntensityKey) ?? 100.0, forKey: cLUTIntensityKey)
            std.set(false, forKey: cLUTTo709Key)
        } else if let first = std.string(forKey: cLUTKey), first.lowercased().contains("log") {
            std.set("", forKey: cLUTKey)
            std.set(false, forKey: cLUTTo709Key)
        }
        std.removeObject(forKey: cLUT2Key)
        std.removeObject(forKey: cLUT2IntensityKey)
    }

    static var video: VideoSettings {
        VideoSettings(useQuality: bool(vUseQualityKey, true),
                      quality: int(vQualityKey, 65),
                      bitrateKbps: int(vBitrateKey, 5000),
                      maxHeight: int(vMaxHeightKey, 0),
                      audioAAC: bool(aAACKey, true),
                      audioKbps: int(aKbpsKey, 160),
                      keepMetadata: bool(vMetaKey, true))
    }
}

enum Outcome {
    case compressed(before: Int, after: Int, saved: URL?)   // saved: new file when the original is kept
    case skipped(String)
}

struct CompressError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum Compressor {
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]

    static func isVideo(_ url: URL) -> Bool { videoExtensions.contains(url.pathExtension.lowercased()) }

    /// Re-encodes `url` to H.265 (with optional colour correction / LUT).
    /// Replace mode: the original goes to the Trash and the new file takes its path.
    /// Copy mode: the result is saved next to the original as "name_converted.ext".
    static func process(_ url: URL,
                        progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Outcome {
        guard isVideo(url) else { return .skipped("Unsupported format") }
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let before = (attrs[.size] as? Int) ?? 0
        let color = Prefs.color
        // Apple Log footage is converted to Rec.709 first (also without any other correction).
        let logInput = LogInput.active(transfer: await VideoCompressor.transferFunction(url), mode: color.logMode)
        var grader = color.isNeutral && !logInput ? nil : try ColorGrader(color)
        if let base = grader, color.hasAuto {
            // Automatic correction is analysed for each video separately.
            let auto = try await AutoGrade.analyze(url, logMode: color.logMode, logEV: color.logExposure) {
                base.analysisInput($0, space: $1, hdr: $2)
            }
            grader = try ColorGrader(color, auto: auto)
        }
        // Graded variants can be kept next to the original as "name 1", "name 2" … instead of replacing it.
        let variant = grader != nil && Prefs.bool(Prefs.cSaveVariantKey, true)
        let replace = Prefs.replaceOriginal && !variant
        let folder = url.deletingLastPathComponent()
        let folderWritable = fm.isWritableFile(atPath: folder.path)
        if !replace && !folderWritable { throw CompressError(message: "Папка недоступна для записи") }

        // Write next to the original (same volume) when possible: videos are big.
        let dir = folderWritable ? folder : fm.temporaryDirectory
        let tmp = dir
            .appendingPathComponent(".FantasticVideoConverter-\(UUID().uuidString)")
            .appendingPathExtension(url.pathExtension.lowercased())
        defer { try? fm.removeItem(at: tmp) }

        try await VideoCompressor.compress(src: url, dst: tmp, settings: Prefs.video, grader: grader,
                                           logInput: logInput, progress: progress)

        let after = (try fm.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
        guard after > 0 else { throw CompressError(message: "Empty output") }
        // Without colour changes a bigger file is pointless; with them the picture itself is the result.
        if replace && grader == nil && after >= before { return .skipped("Already optimal") }

        // Keep the original timestamps (created / modified) and permissions.
        var keep: [FileAttributeKey: Any] = [:]
        for k in [FileAttributeKey.modificationDate, .creationDate, .posixPermissions] {
            if let v = attrs[k] { keep[k] = v }
        }
        try? fm.setAttributes(keep, ofItemAtPath: tmp.path)

        if !replace {
            let base = url.deletingPathExtension().lastPathComponent
            let dst = variant ? numberedURL(folder, base, url.pathExtension)
                              : uniqueURL(folder, base + "_converted", url.pathExtension)
            try fm.moveItem(at: tmp, to: dst)
            try? fm.setAttributes(keep, ofItemAtPath: dst.path)
            return .compressed(before: before, after: after, saved: dst)
        }

        var trashed: NSURL?
        try fm.trashItem(at: url, resultingItemURL: &trashed)
        do {
            try fm.moveItem(at: tmp, to: url)
        } catch {
            if let t = trashed as URL? { try? fm.moveItem(at: t, to: url) } // roll back
            throw error
        }
        try? fm.setAttributes(keep, ofItemAtPath: url.path)
        return .compressed(before: before, after: after, saved: nil)
    }

    /// First free "name N.ext" (N = 1, 2, 3 …).
    private static func numberedURL(_ dir: URL, _ base: String, _ ext: String) -> URL {
        var i = 1
        while true {
            let u = dir.appendingPathComponent("\(base) \(i)").appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: u.path) { return u }
            i += 1
        }
    }

    private static func uniqueURL(_ dir: URL, _ base: String, _ ext: String) -> URL {
        var u = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var i = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = dir.appendingPathComponent("\(base) \(i)").appendingPathExtension(ext)
            i += 1
        }
        return u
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
