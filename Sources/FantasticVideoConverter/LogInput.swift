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

    /// Apple Log → Rec.709 conversion table (64³).
    static let cube: CubeLUT = BuiltinLUTs.table(size: 64) { BuiltinLUTs.appleLogTo709($0) }

    /// The decoded frame as plain R'G'B' code values (no colour management).
    static func raw(_ buffer: CVPixelBuffer) -> CIImage {
        CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
    }

    /// Raw Apple Log values → Rec.709 picture in the Core Image working space.
    static func convert(_ raw: CIImage) -> CIImage {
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
