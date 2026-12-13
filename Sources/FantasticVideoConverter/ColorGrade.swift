import Foundation
import CoreImage

/// Basic colour correction + LUT. Slider values are "UI units" (0 = no change).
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

    var hasLUT: Bool { !lutName.isEmpty && lutIntensity > 0 }
    var hasAdjustments: Bool {
        exposure != 0 || contrast != 0 || highlights != 0 || shadows != 0
            || saturation != 0 || vibrance != 0 || temperature != 0 || tint != 0
    }
    var isNeutral: Bool { !hasLUT && !hasAdjustments }
}

/// Applies `ColorSettings` to Core Image frames. Order: basic correction first (as on log footage
/// before a conversion LUT), then the LUT mixed with the corrected image by its intensity.
struct ColorGrader {
    let settings: ColorSettings
    private let lut: CubeLUT?

    init(_ settings: ColorSettings) throws {
        self.settings = settings
        lut = settings.hasLUT ? try LUTFiles.load(settings.lutName) : nil
    }

    /// `lutSpace`: the colour space the LUT expects its input in (the video's own space, e.g. Rec.709).
    func apply(_ input: CIImage, lutSpace: CGColorSpace) -> CIImage {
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

        if let lut, s.hasLUT {
            let before = img
            run("CIColorCubeWithColorSpace", [
                "inputCubeDimension": lut.size,
                "inputCubeData": lut.data,
                "inputColorSpace": lutSpace,
            ])
            if s.lutIntensity < 100, let mix = CIFilter(name: "CIMix") {
                mix.setValue(img, forKey: kCIInputImageKey)
                mix.setValue(before, forKey: kCIInputBackgroundImageKey)
                mix.setValue(s.lutIntensity / 100, forKey: "inputAmount")
                if let out = mix.outputImage { img = out }
            }
        }
        return img.cropped(to: input.extent)
    }
}
