import Foundation
import CoreImage
import CoreVideo

/// Input colour management for Apple Log footage (iPhone 15 Pro and newer).
///
/// Apple Log is converted to display-referred Rec.709 *before* anything else, so automatic correction,
/// the sliders and every creative LUT (built-in or your own Rec.709 LUTs) work on a normal picture.
/// The conversion reads the raw code values itself (Core Image colour management is switched off for
/// the source), so it does not depend on how well the system understands the Apple Log tags.
enum LogInput {
    /// Mode: 0 = detect from the file's tags, 1 = always treat the source as Apple Log, 2 = never convert.
    static func isAppleLog(transfer: String?) -> Bool { transfer?.lowercased().contains("log") ?? false }

    static func active(transfer: String?, mode: Int) -> Bool {
        mode == 1 || (mode == 0 && isAppleLog(transfer: transfer))
    }

    /// Apple's official "Apple Log to Rec709 3DLUT v1.0", shipped inside the app (65³).
    static let appleLUT: (lut: CubeLUT, table: [Float])? = {
        guard let url = Bundle.main.url(forResource: "AppleLogToRec709-v1.0", withExtension: "cube"),
              let lut = try? CubeLUT.load(url, limit: 128) else { return nil }
        return (lut, lut.floats)
    }()

    static var usesAppleLUT: Bool { appleLUT != nil }

    private static let lock = NSLock()
    private static var cached: (ev: Double, lut: CubeLUT)?

    /// Conversion table for an exposure offset: the shift is done in linear light (decode Apple Log,
    /// multiply by 2^EV, encode again), then Apple's LUT is applied. Built once per exposure value.
    static func cube(ev: Double) -> CubeLUT {
        lock.lock(); defer { lock.unlock() }
        if let c = cached, c.ev == ev { return c.lut }
        let k = powf(2, Float(ev))
        func shift(_ p: Float) -> Float { encode(decode(p) * k) }
        let lut: CubeLUT
        if let apple = appleLUT {
            lut = BuiltinLUTs.table(size: 64) { e in
                apple.lut.sample(SIMD3(shift(e.x), shift(e.y), shift(e.z)), apple.table)
            }
        } else {
            // Fallback when the resource is missing (e.g. `swift run`): the app's own approximation.
            lut = BuiltinLUTs.table(size: 64) { e in BuiltinLUTs.appleLogTo709(SIMD3(shift(e.x), shift(e.y), shift(e.z))) }
        }
        cached = (ev, lut)
        return lut
    }

    // Apple Log curve (Apple Log Profile white paper).
    private static let r0: Float = -0.05641088, rt: Float = 0.01, c: Float = 47.28711236
    private static let b: Float = 0.00964052, g: Float = 0.08550479, beta: Float = 0.69336945

    /// Code value → scene linear reflectance.
    static func decode(_ p: Float) -> Float {
        let pt = c * (rt - r0) * (rt - r0)
        if p >= pt { return powf(2, (p - beta) / g) - b }
        if p >= 0 { return sqrtf(p / c) + r0 }
        return r0
    }

    /// Scene linear reflectance → code value.
    static func encode(_ r: Float) -> Float {
        if r >= rt { return g * log2f(r + b) + beta }
        if r >= r0 { return c * (r - r0) * (r - r0) }
        return 0
    }

    /// The decoded frame as plain R'G'B' code values (no colour management).
    static func raw(_ buffer: CVPixelBuffer) -> CIImage {
        CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
    }

    /// Raw Apple Log values → Rec.709 picture in the Core Image working space.
    static func convert(_ raw: CIImage, ev: Double) -> CIImage {
        let cube = cube(ev: ev)
        guard let f = CIFilter(name: "CIColorCube") else { return raw }
        f.setValue(raw, forKey: kCIInputImageKey)
        f.setValue(cube.size, forKey: "inputCubeDimension")
        f.setValue(cube.data, forKey: "inputCubeData")
        guard let out = f.outputImage else { return raw }
        return out.matchedToWorkingSpace(from: ColorGrader.rec709) ?? out
    }

    /// The untouched log picture for "before" in the preview (shown flat, as log looks).
    static func flat(_ raw: CIImage) -> CIImage { raw.matchedToWorkingSpace(from: ColorGrader.rec709) ?? raw }
}
