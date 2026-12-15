import Foundation
import CoreImage
import AppKit

/// A 3D colour lookup table ready for `CIColorCubeWithColorSpace` (RGBA Float32, red changes fastest).
struct CubeLUT {
    let size: Int
    let data: Data
    /// Trilinear lookup (input 0…1 per channel).
    func sample(_ v: SIMD3<Float>, _ table: [Float]) -> SIMD3<Float> {
        let n = size
        func split(_ t: Float) -> (Int, Int, Float) {
            let f = min(max(t, 0), 1) * Float(n - 1)
            let i0 = min(Int(f), n - 1)
            return (i0, min(i0 + 1, n - 1), f - Float(i0))
        }
        let (r0, r1, fr) = split(v.x), (g0, g1, fg) = split(v.y), (b0, b1, fb) = split(v.z)
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
            let o = (r + g * n + b * n * n) * 4
            return SIMD3(table[o], table[o + 1], table[o + 2])
        }
        let c00 = at(r0, g0, b0) * (1 - fr) + at(r1, g0, b0) * fr
        let c10 = at(r0, g1, b0) * (1 - fr) + at(r1, g1, b0) * fr
        let c01 = at(r0, g0, b1) * (1 - fr) + at(r1, g0, b1) * fr
        let c11 = at(r0, g1, b1) * (1 - fr) + at(r1, g1, b1) * fr
        let c0 = c00 * (1 - fg) + c10 * fg
        let c1 = c01 * (1 - fg) + c11 * fg
        return c0 * (1 - fb) + c1 * fb
    }

    var floats: [Float] { data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }

    /// Marked in the file with a "# FVC_OUTPUT REC709" comment: converts log footage to Rec.709.
    var outputsRec709 = false

    static let maxSize = 64

    static func load(_ url: URL, limit: Int = maxSize) throws -> CubeLUT {
        let text: String
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            text = utf8
        } else {
            text = try String(contentsOf: url, encoding: .isoLatin1)
        }
        return try parse(text, limit: limit)
    }

    /// Parses an Adobe / Resolve `.cube` file (3D or 1D, any DOMAIN_MIN / DOMAIN_MAX).
    static func parse(_ text: String, limit: Int = maxSize) throws -> CubeLUT {
        var lut = try parseTable(text, limit: limit)
        lut.outputsRec709 = text.range(of: "FVC_OUTPUT REC709", options: .caseInsensitive) != nil
        return lut
    }

    private static func parseTable(_ text: String, limit: Int) throws -> CubeLUT {
        var size3 = 0, size1 = 0
        var dMin: [Float] = [0, 0, 0], dMax: [Float] = [1, 1, 1]
        var values: [Float] = []

        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            let nums = parts.dropFirst().compactMap { Float($0) }
            switch parts[0].uppercased() {
            case "LUT_3D_SIZE": size3 = Int(nums.first ?? 0)
            case "LUT_1D_SIZE": size1 = Int(nums.first ?? 0)
            case "DOMAIN_MIN": if nums.count >= 3 { dMin = Array(nums.prefix(3)) }
            case "DOMAIN_MAX": if nums.count >= 3 { dMax = Array(nums.prefix(3)) }
            case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                if nums.count >= 2 { dMin = [nums[0], nums[0], nums[0]]; dMax = [nums[1], nums[1], nums[1]] }
            default:
                if parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                    values += [r, g, b]
                }
                // Other keywords (TITLE …) are ignored.
            }
        }
        for i in 0..<3 where dMax[i] <= dMin[i] { throw CompressError(message: "LUT: неверный DOMAIN") }

        if size3 >= 2 {
            guard size3 <= 256, values.count >= size3 * size3 * size3 * 3 else {
                throw CompressError(message: "LUT: не хватает данных для размера \(size3)")
            }
            let isUnitDomain = dMin == [0, 0, 0] && dMax == [1, 1, 1]
            if isUnitDomain && size3 <= limit {
                return CubeLUT(size: size3, data: rgba(values, count: size3 * size3 * size3))
            }
            let n = min(size3, limit)
            return resample(n: n, dMin: dMin, dMax: dMax) { x, y, z in
                trilinear(values, size: size3, x, y, z)
            }
        }
        if size1 >= 2 {
            guard size1 <= 65536, values.count >= size1 * 3 else {
                throw CompressError(message: "LUT: не хватает данных для размера \(size1)")
            }
            return resample(n: 33, dMin: dMin, dMax: dMax) { x, y, z in
                (linear(values, size: size1, channel: 0, x),
                 linear(values, size: size1, channel: 1, y),
                 linear(values, size: size1, channel: 2, z))
            }
        }
        throw CompressError(message: "LUT: нет LUT_3D_SIZE / LUT_1D_SIZE")
    }

    // MARK: - Helpers

    private static func rgba(_ rgb: [Float], count: Int) -> Data {
        var out = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            out[i * 4] = rgb[i * 3]; out[i * 4 + 1] = rgb[i * 3 + 1]; out[i * 4 + 2] = rgb[i * 3 + 2]
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Builds an `n³` cube over input 0…1; `sample` receives coordinates normalised to the source domain.
    private static func resample(n: Int, dMin: [Float], dMax: [Float],
                                 sample: (Float, Float, Float) -> (Float, Float, Float)) -> CubeLUT {
        var out = [Float](repeating: 1, count: n * n * n * 4)
        func norm(_ i: Int, _ c: Int) -> Float {
            let v = Float(i) / Float(n - 1)
            return min(max((v - dMin[c]) / (dMax[c] - dMin[c]), 0), 1)
        }
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let (vr, vg, vb) = sample(norm(r, 0), norm(g, 1), norm(b, 2))
                    let o = (r + g * n + b * n * n) * 4
                    out[o] = vr; out[o + 1] = vg; out[o + 2] = vb
                }
            }
        }
        return CubeLUT(size: n, data: out.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    private static func trilinear(_ v: [Float], size n: Int, _ x: Float, _ y: Float, _ z: Float) -> (Float, Float, Float) {
        func split(_ t: Float) -> (Int, Int, Float) {
            let f = t * Float(n - 1)
            let i0 = min(Int(f), n - 1)
            return (i0, min(i0 + 1, n - 1), f - Float(i0))
        }
        let (r0, r1, fr) = split(x), (g0, g1, fg) = split(y), (b0, b1, fb) = split(z)
        var res: (Float, Float, Float) = (0, 0, 0)
        for (bi, wb) in [(b0, 1 - fb), (b1, fb)] {
            for (gi, wg) in [(g0, 1 - fg), (g1, fg)] {
                for (ri, wr) in [(r0, 1 - fr), (r1, fr)] {
                    let w = wr * wg * wb
                    if w == 0 { continue }
                    let o = (ri + gi * n + bi * n * n) * 3
                    res.0 += v[o] * w; res.1 += v[o + 1] * w; res.2 += v[o + 2] * w
                }
            }
        }
        return res
    }

    private static func linear(_ v: [Float], size n: Int, channel c: Int, _ t: Float) -> Float {
        let f = t * Float(n - 1)
        let i0 = min(Int(f), n - 1), i1 = min(i0 + 1, n - 1)
        let k = f - Float(i0)
        return v[i0 * 3 + c] * (1 - k) + v[i1 * 3 + c] * k
    }
}

/// LUT files stored inside the app: ~/Library/Application Support/Fantastic Video Converter/LUTs.
enum LUTFiles {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Fantastic Video Converter/LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name).appendingPathExtension("cube") }

    static func isLUT(_ url: URL) -> Bool { url.pathExtension.lowercased() == "cube" }

    static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])) ?? []
        return files.filter(isLUT).map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static let lock = NSLock()
    private static var cache: [String: (Date, CubeLUT)] = [:]

    /// Loads a LUT from the library (cached until the file changes).
    static func load(_ name: String) throws -> CubeLUT {
        let u = url(name)
        guard let mod = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date else {
            throw CompressError(message: "LUT «\(name)» не найден")
        }
        lock.lock()
        if let hit = cache[name], hit.0 == mod { lock.unlock(); return hit.1 }
        lock.unlock()
        let lut = try CubeLUT.load(u)
        lock.lock(); cache[name] = (mod, lut); lock.unlock()
        return lut
    }
}

/// The LUT library shown in the window.
@MainActor
final class LUTStore: ObservableObject {
    static let shared = LUTStore()
    @Published private(set) var names: [String] = LUTFiles.names()
    @Published var message: String?

    init() {
        // Built-in looks are written once (removed ones stay removed until "Restore").
        if UserDefaults.standard.integer(forKey: BuiltinLUTs.versionKey) < BuiltinLUTs.version {
            for name in BuiltinLUTs.retired {
                try? FileManager.default.removeItem(at: LUTFiles.url(name))
                if UserDefaults.standard.string(forKey: Prefs.cLUTKey) == name {
                    UserDefaults.standard.set("", forKey: Prefs.cLUTKey)
                }
            }
            BuiltinLUTs.install(overwrite: false)
            UserDefaults.standard.set(BuiltinLUTs.version, forKey: BuiltinLUTs.versionKey)
            names = LUTFiles.names()
        }
    }

    /// Writes the built-in looks again (restores removed or changed ones).
    func restoreBuiltins() {
        BuiltinLUTs.install(overwrite: true)
        reload()
        message = "Встроенные LUT восстановлены"
    }

    func reload() { names = LUTFiles.names() }

    /// Validates and copies `.cube` files into the library (a file with the same name is replaced).
    @discardableResult
    func importFiles(_ urls: [URL]) -> [String] {
        var added: [String] = [], failed: [String] = []
        let fm = FileManager.default
        for u in urls where LUTFiles.isLUT(u) {
            let name = u.deletingPathExtension().lastPathComponent
            do {
                _ = try CubeLUT.load(u)
                let dst = LUTFiles.url(name)
                if dst.standardizedFileURL != u.standardizedFileURL {
                    if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                    try fm.copyItem(at: u, to: dst)
                    try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dst.path)
                }
                added.append(name)
            } catch {
                failed.append("\(u.lastPathComponent): \(error.localizedDescription)")
            }
        }
        reload()
        var parts: [String] = []
        if !added.isEmpty { parts.append("Добавлено LUT: \(added.joined(separator: ", "))") }
        if !failed.isEmpty { parts.append("Ошибка: \(failed.joined(separator: "; "))") }
        message = parts.isEmpty ? nil : parts.joined(separator: "\n")
        return added
    }

    func remove(_ name: String) {
        try? FileManager.default.trashItem(at: LUTFiles.url(name), resultingItemURL: nil)
        reload()
    }

    func revealFolder() { NSWorkspace.shared.open(LUTFiles.folder) }
}
