import Foundation
import AVFoundation
import CoreImage
import CoreGraphics

// MARK: - Settings

/// Color correction: optional 3D LUT (.cube) plus basic adjustments. Shared by the live preview and by export.
struct ColorGrade: Codable, Equatable {
    var lutPath: String? = nil        // copy of the .cube file inside Application Support
    var lutName: String? = nil
    var lutIntensity: Double = 1      // 0...1 (mix between original and LUT)
    var exposure: Double = 0          // EV, -3...3 (applied before the LUT)
    var temperature: Double = 6500    // K, 2500...12000 (applied before the LUT)
    var tint: Double = 0              // -100...100 (applied before the LUT)
    var contrast: Double = 1          // 0.5...1.5 (applied after the LUT)
    var saturation: Double = 1        // 0...2 (applied after the LUT)
    var applyToExport: Bool = true

    var isIdentity: Bool {
        lutPath == nil && exposure == 0 && temperature == 6500 && tint == 0 && contrast == 1 && saturation == 1
    }

    private static let key = "colorGrade"

    static func load() -> ColorGrade {
        guard let data = UserDefaults.standard.data(forKey: key),
              let g = try? JSONDecoder().decode(ColorGrade.self, from: data) else { return ColorGrade() }
        // A LUT file that disappeared must not break export.
        if let p = g.lutPath, !FileManager.default.fileExists(atPath: p) {
            var fixed = g
            fixed.lutPath = nil
            fixed.lutName = nil
            return fixed
        }
        return g
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: - .cube LUT

struct CubeLUT {
    let size: Int
    let data: Data          // RGBA Float32, red index varies fastest (the layout Core Image expects)
    let title: String?

    static func parse(_ text: String) throws -> CubeLUT {
        var size3 = 0, size1 = 0
        var title: String?
        var rows: [(Float, Float, Float)] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let first = parts.first else { continue }
            switch first.uppercased() {
            case "TITLE":
                title = String(line.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
                continue
            case "LUT_3D_SIZE": size3 = Int(parts.dropFirst().first ?? "") ?? 0; continue
            case "LUT_1D_SIZE": size1 = Int(parts.dropFirst().first ?? "") ?? 0; continue
            case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE": continue
            default: break
            }
            if parts.count >= 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                rows.append((r, g, b))
            }
        }

        var floats: [Float] = []
        let n: Int
        if size3 >= 2 {
            guard size3 <= 256, rows.count == size3 * size3 * size3 else {
                throw CompressError(message: "Некорректный .cube: ожидалось \(size3 * size3 * size3) строк, найдено \(rows.count)")
            }
            n = size3
            floats.reserveCapacity(rows.count * 4)
            for (r, g, b) in rows { floats += [r, g, b, 1] }
        } else if size1 >= 2 {
            guard rows.count == size1 else {
                throw CompressError(message: "Некорректный .cube (1D): ожидалось \(size1) строк, найдено \(rows.count)")
            }
            // Expand the 1D curves into a 33-point 3D cube.
            n = 33
            func sample(_ channel: Int, _ x: Float) -> Float {
                let p = min(max(x, 0), 1) * Float(size1 - 1)
                let i = min(Int(p), size1 - 2)
                let f = p - Float(i)
                func v(_ row: (Float, Float, Float)) -> Float { channel == 0 ? row.0 : (channel == 1 ? row.1 : row.2) }
                return v(rows[i]) * (1 - f) + v(rows[i + 1]) * f
            }
            floats.reserveCapacity(n * n * n * 4)
            for b in 0..<n {
                for g in 0..<n {
                    for r in 0..<n {
                        let d = Float(n - 1)
                        floats += [sample(0, Float(r) / d), sample(1, Float(g) / d), sample(2, Float(b) / d), 1]
                    }
                }
            }
        } else {
            throw CompressError(message: "Файл не похож на .cube LUT (нет LUT_3D_SIZE)")
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return CubeLUT(size: n, data: data, title: title)
    }
}

final class LUTCache: @unchecked Sendable {
    static let shared = LUTCache()
    private let lock = NSLock()
    private var cache: [String: CubeLUT] = [:]

    func lut(for path: String) -> CubeLUT? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[path] { return c }
        guard let text = (try? String(contentsOfFile: path, encoding: .utf8))
                ?? (try? String(contentsOfFile: path, encoding: .isoLatin1)),
              let lut = try? CubeLUT.parse(text) else { return nil }
        cache[path] = lut
        return lut
    }

    /// Validates a .cube file and copies it into Application Support so it stays available later.
    static func importLUT(_ url: URL) throws -> (path: String, name: String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let text: String
        if let t = try? String(contentsOf: url, encoding: .utf8) {
            text = t
        } else {
            text = try String(contentsOf: url, encoding: .isoLatin1)
        }
        let lut = try CubeLUT.parse(text)
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FantasticVideoCompressor/LUTs", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try fm.copyItem(at: url, to: dst)
        let name = (lut.title?.isEmpty == false ? lut.title! : url.deletingPathExtension().lastPathComponent)
        return (dst.path, name)
    }
}

// MARK: - Core Image pipeline

enum GradeProcessor {
    static func apply(_ image: CIImage, grade g: ColorGrade) -> CIImage {
        var img = image

        func run(_ name: String, _ params: [String: Any]) {
            var p = params
            p[kCIInputImageKey] = img
            if let out = CIFilter(name: name, parameters: p)?.outputImage { img = out }
        }

        // Before the LUT (matters most for Log footage): exposure and white balance.
        if g.exposure != 0 { run("CIExposureAdjust", ["inputEV": g.exposure]) }
        if g.temperature != 6500 || g.tint != 0 {
            run("CITemperatureAndTint", ["inputNeutral": CIVector(x: g.temperature, y: g.tint),
                                         "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }

        // LUT, evaluated in Rec.709-encoded values (the space most technical LUTs expect).
        if let path = g.lutPath, let lut = LUTCache.shared.lut(for: path) {
            let before = img
            let space = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
            run("CIColorCubeWithColorSpace", ["inputCubeDimension": lut.size,
                                              "inputCubeData": lut.data,
                                              "inputColorSpace": space])
            if g.lutIntensity < 0.999 {
                let graded = img
                img = before
                run("CIDissolveTransition", ["inputTargetImage": graded, "inputTime": g.lutIntensity])
            }
        }

        // After the LUT: contrast and saturation.
        if g.contrast != 1 || g.saturation != 1 {
            run("CIColorControls", ["inputContrast": g.contrast, "inputSaturation": g.saturation, "inputBrightness": 0.0])
        }
        return img.cropped(to: image.extent)
    }

    /// A video composition that grades every frame. `provider` is read per frame, so the preview can change live.
    /// With `target`, frames are scaled to that size and tagged Rec.709 (used for export).
    static func makeComposition(asset: AVAsset, target: CGSize?,
                                provider: @escaping @Sendable () -> (ColorGrade, Bool)) -> AVMutableVideoComposition {
        let comp = AVMutableVideoComposition(asset: asset, applyingCIFiltersWithHandler: { request in
            let (grade, bypass) = provider()
            let source = request.sourceImage
            var out = bypass ? source : GradeProcessor.apply(source, grade: grade)
            if let t = target {
                let e = source.extent
                if e.width > 0, e.height > 0, (abs(e.width - t.width) > 0.5 || abs(e.height - t.height) > 0.5) {
                    out = out.transformed(by: CGAffineTransform(scaleX: t.width / e.width, y: t.height / e.height))
                }
                out = out.cropped(to: CGRect(origin: .zero, size: t))
            }
            request.finish(with: out, context: nil)
        })
        if let t = target {
            comp.renderSize = t
            comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        return comp
    }
}
