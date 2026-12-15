import Foundation
import CoreImage

/// Automatic colour correction computed once per video (constant for the whole clip, so it never flickers).
///
/// Method: 8 frames spread over the clip are analysed together.
/// * White balance — "grey pixels": near-neutral mid-tone pixels are averaged in linear light and the
///   channel gains that make them neutral are used (falls back to grey-world when there are too few).
/// * Levels — black / white points from the 0.5 % / 99.5 % luma percentiles (never clipping more).
/// * Exposure — a mid-tone gamma that brings the median luma to a natural 45 %.
/// * Saturation — nudged towards a natural average (only a little, and never on black & white footage).
/// HDR (HLG / PQ) footage gets only white balance and saturation, its tone curve is left alone.
struct AutoGrade: Equatable, Sendable {
    var gains: SIMD3<Float> = [1, 1, 1]
    var black: Float = 0
    var white: Float = 1
    var gamma: Float = 1
    var saturation: Float = 1
    var contrast: Float = 0      // extra S-curve for flat pictures (0…0.5)

    static let frames = 8

    /// `prepare` maps a decoded frame to what the correction will act on (e.g. a log → Rec.709 LUT).
    static func analyze(_ url: URL, logMode: Int = 0, logEV: Double = -0.5,
                        prepare: @escaping @Sendable (CIImage, CGColorSpace, Bool) -> (CIImage, CGColorSpace, Bool))
        async throws -> AutoGrade {
        var stats = Stats()
        var hdr = false, pq = false
        var decoded = 0
        for i in 0..<frames {
            try Task.checkCancellation()
            guard let src = try? await PreviewSource.decode(url, at: (Double(i) + 0.5) / Double(frames),
                                                               maxSide: 192, logMode: logMode, logEV: logEV)
            else { continue }
            let (img, space, isHDR) = prepare(src.image, src.colorSpace, src.isHDR)
            hdr = isHDR
            pq = isHDR && src.isPQ
            stats.add(pixels(img, space: space))
            decoded += 1
        }
        guard decoded > 0 else { throw CompressError(message: "Автокоррекция: не удалось прочитать кадры") }
        return stats.result(hdr: hdr, pq: pq)
    }

    private static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

    /// Encoded RGBA values of `img` in `space`.
    private static func pixels(_ img: CIImage, space: CGColorSpace) -> [Float] {
        let r = img.extent.integral
        let w = Int(r.width), h = Int(r.height)
        guard w > 0, h > 0 else { return [] }
        var buf = [Float](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { p in
            context.render(img, toBitmap: p.baseAddress!, rowBytes: w * 16, bounds: r, format: .RGBAf, colorSpace: space)
        }
        return buf
    }

    // MARK: - Statistics

    private struct Stats {
        var hist = [Int](repeating: 0, count: 256)
        var neutral = SIMD3<Double>(repeating: 0), neutralW = 0.0
        var mid = SIMD3<Double>(repeating: 0), midN = 0.0
        var satSum = 0.0, satN = 0.0
        var count = 0

        mutating func add(_ px: [Float]) {
            var i = 0
            while i + 3 < px.count {
                let e = SIMD3<Float>(px[i], px[i + 1], px[i + 2]).clamped(lowerBound: .zero, upperBound: .one)
                i += 4
                let y = luma(e)
                hist[min(255, Int(y * 255))] += 1
                count += 1
                guard y > 0.12 && y < 0.9 else { continue }
                let mx = e.max(), mn = e.min()
                let sat = mx > 0.001 ? (mx - mn) / mx : 0
                let lin = SIMD3<Double>(vpow(e, 2.2))
                mid += lin; midN += 1
                satSum += Double(sat); satN += 1
                if sat < 0.22 {
                    let w = Double(1 - sat / 0.22)
                    neutral += lin * w; neutralW += w
                }
            }
        }

        func percentile(_ p: Double) -> Float {
            let target = Int(Double(count) * p)
            var acc = 0
            for (b, n) in hist.enumerated() {
                acc += n
                if acc >= target { return Float(b) / 255 }
            }
            return 1
        }

        func result(hdr: Bool, pq: Bool) -> AutoGrade {
            var g = AutoGrade()
            guard count > 0 else { return g }

            // White balance (grey pixels, else grey world), luminance preserving.
            let useNeutral = neutralW > Double(max(midN, 1)) * 0.05
            let m = useNeutral ? neutral / neutralW : (midN > 0 ? mid / midN : SIMD3(1, 1, 1))
            if m.min() > 1e-5 {
                var gains = SIMD3<Float>(Float(m.y / m.x), 1, Float(m.y / m.z))
                gains /= luma(gains)
                g.gains = gains.clamped(lowerBound: SIMD3(repeating: 0.75), upperBound: SIMD3(repeating: 1.33))
            }

            // Saturation towards ~0.3 average (HSV), within ±20 %.
            if satN > 0 {
                let avg = satSum / satN
                if avg > 0.03 { g.saturation = Float(min(max(0.3 / avg, 0.85), 1.2)) }
            }
            if pq { return g } // PQ: absolute brightness, leave the tone curve alone

            // Levels: black / white points from the luma percentiles. HLG keeps its highlight range.
            g.black = min(percentile(0.005), hdr ? 0.08 : 0.14)
            g.white = hdr ? 1 : max(percentile(0.995), 0.62)
            let range = max(g.white - g.black, 0.1)
            func norm(_ p: Double) -> Float { min(max((percentile(p) - g.black) / range, 0.02), 0.98) }

            // Mid-tones: median luma to a natural level (HLG reference is lower).
            let target: Float = hdr ? 0.38 : 0.45
            g.gamma = min(max(logf(target) / logf(norm(0.5)), hdr ? 0.75 : 0.6), hdr ? 1.35 : 1.6)

            // Contrast: flat pictures (narrow 5–95 % spread after levels) get an S-curve.
            let lo = powf(norm(0.05), g.gamma), hi = powf(norm(0.95), g.gamma)
            g.contrast = min(max((0.62 - (hi - lo)) * 1.4, 0), hdr ? 0.25 : 0.5)
            return g
        }
    }

    /// What the correction does, in words (for the preview).
    var summary: String {
        var parts: [String] = []
        let warm = gains.x / gains.z
        if warm > 1.03 { parts.append("теплее") } else if warm < 0.97 { parts.append("холоднее") }
        let magenta = gains.y / ((gains.x + gains.z) / 2)
        if magenta < 0.97 { parts.append("меньше зелени") } else if magenta > 1.03 { parts.append("меньше пурпура") }
        if gamma < 0.93 { parts.append("светлее") } else if gamma > 1.07 { parts.append("темнее") }
        if black > 0.02 || white < 0.97 { parts.append("уровни \(Int(black * 100))–\(Int(white * 100))%") }
        if contrast > 0.05 { parts.append("контраст +\(Int(contrast * 100))") }
        if abs(saturation - 1) > 0.03 {
            parts.append("насыщенность \(saturation > 1 ? "+" : "")\(Int((saturation - 1) * 100))%")
        }
        return parts.isEmpty ? "картинка уже в норме" : parts.joined(separator: " · ")
    }

    // MARK: - LUT

    /// The correction as a 33³ LUT on encoded values, blended with identity by `strength` (0…1).
    func cube(strength s: Float) -> CubeLUT {
        let n = 33
        var out = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for gi in 0..<n {
                for r in 0..<n {
                    let e = SIMD3<Float>(Float(r), Float(gi), Float(b)) / Float(n - 1)
                    var v = vpow(vpow(e, 2.2) * gains, 1 / 2.2)
                    v = ((v - black) / max(white - black, 0.1)).clamped(lowerBound: .zero, upperBound: .one)
                    v = vpow(v, gamma)
                    if contrast > 0 { v += (v * v * (3 - 2 * v) - v) * contrast }
                    let y = luma(v)
                    v = (SIMD3(repeating: y) + (v - y) * saturation).clamped(lowerBound: .zero, upperBound: .one)
                    v = e + (v - e) * s
                    let o = (r + gi * n + b * n * n) * 4
                    out[o] = v.x; out[o + 1] = v.y; out[o + 2] = v.z
                }
            }
        }
        return CubeLUT(size: n, data: out.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}

// MARK: - Small vector helpers (shared with the built-in looks)

func luma(_ v: SIMD3<Float>) -> Float { 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z }

func vpow(_ v: SIMD3<Float>, _ p: Float) -> SIMD3<Float> {
    SIMD3(powf(max(v.x, 0), p), powf(max(v.y, 0), p), powf(max(v.z, 0), p))
}

func vpow(_ v: SIMD3<Float>, _ p: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(powf(max(v.x, 0), p.x), powf(max(v.y, 0), p.y), powf(max(v.z, 0), p.z))
}
