import Foundation
import CoreImage

/// Basic colour correction + LUT + automatic correction. Slider values are "UI units" (0 = no change).
struct ColorSettings: Equatable {
    var exposure = 0.0      // EV, -2…2
    var contrast = 0.0      // -100…100
    var highlights = 0.0    // 0…100 (highlight recovery)
    var shadows = 0.0       // -100…100
    var saturation = 0.0    // -100…100
    var vibrance = 0.0      // -100…100
    var temperature = 0.0   // -100…100 (cold ↔ warm)
    var tint = 0.0          // -100…100 (green ↔ magenta)
    var lutName = ""        // name in the LUT library, "" = none
    var lutIntensity = 100.0 // 0…100 %
    var lutTo709 = false    // the LUT converts log footage to Rec.709 (output is tagged Rec.709)
    var lut2Name = ""       // second LUT, applied after the first one
    var lut2Intensity = 100.0
    var autoEnabled = false // automatic per-video correction
    var autoStrength = 85.0 // 0…100 %
    var logMode = 0         // Apple Log input: 0 = detect, 1 = always, 2 = never convert (see LogInput)

    var hasLUT: Bool { !lutName.isEmpty && lutIntensity > 0 }
    var hasLUT2: Bool { !lut2Name.isEmpty && lut2Intensity > 0 }
    var lutSummary: String { [hasLUT ? lutName : "", hasLUT2 ? lut2Name : ""].filter { !$0.isEmpty }.joined(separator: " + ") }
    var hasAuto: Bool { autoEnabled && autoStrength > 0 }
    var hasAdjustments: Bool {
        exposure != 0 || contrast != 0 || highlights != 0 || shadows != 0
            || saturation != 0 || vibrance != 0 || temperature != 0 || tint != 0
    }
    var isNeutral: Bool { !hasLUT && !hasLUT2 && !hasAdjustments && !hasAuto }
}

/// Applies `ColorSettings` to Core Image frames.
/// Creative LUT:     auto → basic correction → LUT (all in the video's colour space).
/// Log → Rec.709 LUT: LUT → auto → basic correction (auto analyses the converted picture).
/// The second LUT always comes last, in the colour space the picture has at that point.
struct ColorGrader {
    let settings: ColorSettings
    private let lut: CubeLUT?
    private let lut2: CubeLUT?
    private let auto: CubeLUT?

    static let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    init(_ settings: ColorSettings, auto: AutoGrade? = nil) throws {
        self.settings = settings
        lut = settings.hasLUT ? try LUTFiles.load(settings.lutName) : nil
        lut2 = settings.hasLUT2 ? try LUTFiles.load(settings.lut2Name) : nil
        self.auto = settings.hasAuto ? auto?.cube(strength: Float(settings.autoStrength / 100)) : nil
    }

    /// The LUT turns the picture into Rec.709: the output must be tagged Rec.709.
    var outputsRec709: Bool { lut != nil && (settings.lutTo709 || lut?.outputsRec709 == true) }

    func outputSpace(for source: CGColorSpace) -> CGColorSpace { outputsRec709 ? Self.rec709 : source }

    /// The picture the automatic analysis should look at, its colour space and whether it is HDR.
    func analysisInput(_ img: CIImage, space: CGColorSpace, hdr: Bool) -> (CIImage, CGColorSpace, Bool) {
        guard outputsRec709, let lut else { return (img, space, hdr) }
        return (convert(img, lut, from: space, to: Self.rec709), Self.rec709, false)
    }

    func apply(_ input: CIImage, sourceSpace: CGColorSpace) -> CIImage {
        var img = input
        if outputsRec709, let lut {
            img = mix(original: img, graded: convert(img, lut, from: sourceSpace, to: Self.rec709),
                      settings.lutIntensity)
            img = applyAuto(img, space: Self.rec709)
            img = applyBasic(img)
        } else {
            img = applyAuto(img, space: sourceSpace)
            img = applyBasic(img)
            if let lut {
                img = mix(original: img, graded: cube(img, lut, space: sourceSpace), settings.lutIntensity)
            }
        }
        if let lut2 {
            img = mix(original: img, graded: cube(img, lut2, space: outputSpace(for: sourceSpace)),
                      settings.lut2Intensity)
        }
        return img.cropped(to: input.extent)
    }

    // MARK: - Stages

    private func applyAuto(_ img: CIImage, space: CGColorSpace) -> CIImage {
        guard let auto else { return img }
        return cube(img, auto, space: space)
    }

    private func applyBasic(_ input: CIImage) -> CIImage {
        let s = settings
        var img = input
        func run(_ name: String, _ params: [String: Any]) {
            guard let f = CIFilter(name: name) else { return }
            f.setValue(img, forKey: kCIInputImageKey)
            for (k, v) in params { f.setValue(v, forKey: k) }
            if let out = f.outputImage { img = out }
        }
        if s.exposure != 0 { run("CIExposureAdjust", [kCIInputEVKey: s.exposure]) }
        if s.temperature != 0 || s.tint != 0 {
            run("CITemperatureAndTint", [
                "inputNeutral": CIVector(x: 6500 + CGFloat(s.temperature) * 30, y: CGFloat(s.tint)),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }
        if s.highlights != 0 || s.shadows != 0 {
            run("CIHighlightShadowAdjust", [
                "inputHighlightAmount": 1 - s.highlights / 100,
                "inputShadowAmount": s.shadows / 100,
                kCIInputRadiusKey: 0,
            ])
        }
        if s.contrast != 0 || s.saturation != 0 {
            run("CIColorControls", [
                kCIInputContrastKey: 1 + s.contrast / 200,
                kCIInputSaturationKey: 1 + s.saturation / 100,
                kCIInputBrightnessKey: 0,
            ])
        }
        if s.vibrance != 0 { run("CIVibrance", ["inputAmount": s.vibrance / 100]) }
        return img
    }

    /// LUT applied to the encoded values of `space` (input and output in the same space).
    private func cube(_ img: CIImage, _ lut: CubeLUT, space: CGColorSpace) -> CIImage {
        guard let f = CIFilter(name: "CIColorCubeWithColorSpace") else { return img }
        f.setValue(img, forKey: kCIInputImageKey)
        f.setValue(lut.size, forKey: "inputCubeDimension")
        f.setValue(lut.data, forKey: "inputCubeData")
        f.setValue(space, forKey: "inputColorSpace")
        return f.outputImage ?? img
    }

    /// LUT reading values encoded in `from` and producing values encoded in `to` (e.g. log → Rec.709).
    private func convert(_ img: CIImage, _ lut: CubeLUT, from: CGColorSpace, to: CGColorSpace) -> CIImage {
        guard let f = CIFilter(name: "CIColorCube") else { return img }
        guard let encoded = img.matchedFromWorkingSpace(to: from) else { return img }
        f.setValue(encoded, forKey: kCIInputImageKey)
        f.setValue(lut.size, forKey: "inputCubeDimension")
        f.setValue(lut.data, forKey: "inputCubeData")
        return f.outputImage?.matchedToWorkingSpace(from: to) ?? img
    }

    private func mix(original: CIImage, graded: CIImage, _ intensity: Double) -> CIImage {
        guard intensity < 100, let mix = CIFilter(name: "CIMix") else { return graded }
        mix.setValue(graded, forKey: kCIInputImageKey)
        mix.setValue(original, forKey: kCIInputBackgroundImageKey)
        mix.setValue(intensity / 100, forKey: "inputAmount")
        return mix.outputImage ?? graded
    }
}
