import Foundation

/// Looks that ship with the app. They are generated here (not copied from anywhere) and written into
/// the LUT library as ordinary .cube files, so they can be removed, restored or used in other apps.
enum BuiltinLUTs {
    static let version = 2
    /// Earlier versions shipped this as a LUT; Apple Log is now converted automatically on input.
    static let retired = ["Apple Log → Rec.709"]
    static let versionKey = "builtinLUTsVersion"

    struct Look {
        let name: String
        let title: String
        var outputsRec709 = false
        let transform: (SIMD3<Float>) -> SIMD3<Float>
    }

    static let looks: [Look] = [
        Look(name: "Кино — Teal & Orange", title: "Blockbuster teal & orange") { v in
            var c = sCurve(v, 0.55)
            let y = luma(c)
            c += SIMD3<Float>(-0.05, 0.015, 0.06) * ((1 - y) * (1 - y) * 1.2)   // teal shadows
            c += SIMD3<Float>(0.06, 0.015, -0.055) * (y * y)                     // warm highlights / skin
            c = keepLuma(c, y)
            return saturate(c, 1.12)
        },
        Look(name: "Кино — Тёплая плёнка", title: "Warm film print") { v in
            var c = gain(v, SIMD3<Float>(1.05, 1.0, 0.91))
            c = sCurve(c, 0.35)
            let y = luma(c)
            c += SIMD3<Float>(-0.01, 0.008, 0.02) * ((1 - y) * (1 - y))           // slightly cyan shadows
            c = rolloff(c, 0.85)
            c = fade(c, 0.035)
            return saturate(c, 0.88)
        },
        Look(name: "Кино — Bleach Bypass", title: "Bleach bypass") { v in
            let y = luma(v)
            var c = v + (SIMD3(repeating: y) - v) * 0.55
            c = sCurve(sCurve(c, 0.6), 0.25)
            return gain(c, SIMD3<Float>(0.99, 1.0, 1.02))
        },
        Look(name: "Кино — Северный холод", title: "Nordic cold") { v in
            var c = gain(v, SIMD3<Float>(0.94, 1.0, 1.08))
            c = sCurve(c, 0.15)
            let y = luma(c)
            c += SIMD3<Float>(-0.01, 0.01, 0.015) * (y * y)
            c = fade(c, 0.05)
            return saturate(c, 0.7)
        },
        Look(name: "Кино — Нуар (Ч-Б)", title: "Noir black & white") { v in
            let y = 0.45 * v.x + 0.45 * v.y + 0.1 * v.z                    // red-filter mix
            var c = SIMD3<Float>(repeating: y)
            c = sCurve(sCurve(c, 1.0), 0.35)
            return fade(c, 0.02)
        },
        Look(name: "Ретро — 70-е", title: "Seventies print") { v in
            var c = gain(v, SIMD3<Float>(1.06, 1.02, 0.88))
            c = sCurve(c, 0.2)
            let y = luma(c)
            c += SIMD3<Float>(0.03, -0.01, 0.04) * ((1 - y) * (1 - y))             // magenta-blue shadows
            c += SIMD3<Float>(0.03, 0.025, -0.04) * (y * y)                        // cream highlights
            c = fade(c, 0.07) * 0.96
            return saturate(c, 0.8)
        },
        Look(name: "Ретро — Матовая пастель", title: "Matte pastel") { v in
            var c = sCurve(v, -0.3)
            let y = luma(c)
            c += SIMD3<Float>(0.02, 0.0, 0.012) * (y * y)
            c = fade(c, 0.1)
            return saturate(c, 0.82)
        },
        Look(name: "Тёплый закат (Golden Hour)", title: "Golden hour") { v in
            var c = gain(v, SIMD3<Float>(1.1, 1.0, 0.82))
            c = sCurve(c, 0.25)
            let y = luma(c)
            c += SIMD3<Float>(0.03, 0.01, -0.03) * (y * y)
            return saturate(c, 1.1)
        },
        Look(name: "Яркий и сочный (Vivid)", title: "Vivid") { v in
            var c = sCurve(v, 0.3)
            let y = luma(c)
            c = SIMD3(repeating: y) + (c - y) * 1.3
            return keepLuma(c, y)
        },
    ]

    /// Writes the looks into the library (all of them, or only the missing ones).
    static func install(overwrite: Bool) {
        for look in looks {
            let url = LUTFiles.url(look.name)
            if !overwrite && FileManager.default.fileExists(atPath: url.path) { continue }
            try? cubeText(look).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// A look as an in-memory LUT (red changes fastest, like .cube files).
    static func table(size n: Int, _ transform: (SIMD3<Float>) -> SIMD3<Float>) -> CubeLUT {
        var out = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let e = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(n - 1)
                    let o = transform(e).clamped(lowerBound: .zero, upperBound: .one)
                    let i = (r + g * n + b * n * n) * 4
                    out[i] = o.x; out[i + 1] = o.y; out[i + 2] = o.z
                }
            }
        }
        return CubeLUT(size: n, data: out.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    static func cubeText(_ look: Look, size n: Int = 33) -> String {
        var s = "# Fantastic Video Converter — built-in look\n"
        if look.outputsRec709 { s += "# FVC_OUTPUT REC709\n" }
        s += "TITLE \"\(look.title)\"\nLUT_3D_SIZE \(n)\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
        s.reserveCapacity(n * n * n * 28)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let e = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(n - 1)
                    let o = look.transform(e).clamped(lowerBound: .zero, upperBound: .one)
                    s += String(format: "%.6f %.6f %.6f\n", o.x, o.y, o.z)
                }
            }
        }
        return s
    }

    // MARK: - Building blocks (on encoded Rec.709-like values 0…1)

    /// Contrast around mid grey: k > 0 adds an S-curve, k < 0 flattens.
    static func sCurve(_ v: SIMD3<Float>, _ k: Float) -> SIMD3<Float> {
        let x = v.clamped(lowerBound: .zero, upperBound: .one)
        let smooth = x * x * (3 - 2 * x)
        return x + (smooth - x) * k
    }

    /// White balance style gain in linear light.
    static func gain(_ v: SIMD3<Float>, _ g: SIMD3<Float>) -> SIMD3<Float> { vpow(vpow(v, 2.2) * g, 1 / 2.2) }

    /// Lifted blacks (film fade).
    static func fade(_ v: SIMD3<Float>, _ a: Float) -> SIMD3<Float> { SIMD3(repeating: a) + v * (1 - a) }

    /// Soft highlight shoulder above `knee`.
    static func rolloff(_ v: SIMD3<Float>, _ knee: Float) -> SIMD3<Float> {
        func f(_ x: Float) -> Float {
            guard x > knee else { return x }
            let r = 1 - knee
            return knee + r * (1 - expf(-(x - knee) / r))
        }
        return SIMD3(f(v.x), f(v.y), f(v.z))
    }

    static func saturate(_ v: SIMD3<Float>, _ k: Float) -> SIMD3<Float> {
        let y = luma(v)
        return SIMD3(repeating: y) + (v - y) * k
    }

    static func keepLuma(_ v: SIMD3<Float>, _ y: Float) -> SIMD3<Float> { v + (y - luma(v)) }

    /// Apple Log (BT.2020) → Rec.709 display: inverse Apple Log curve, gamut matrix, filmic tone map.
    static func appleLogTo709(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let r0: Float = -0.05641088, rt: Float = 0.01, c: Float = 47.28711236
        let b: Float = 0.00964052, g: Float = 0.08550479, beta: Float = 0.69336945
        let pt = c * (rt - r0) * (rt - r0)
        func decode(_ x: Float) -> Float {
            if x >= pt { return powf(2, (x - beta) / g) - b }
            if x >= 0 { return sqrtf(x / c) + r0 }
            return r0
        }
        let lin = SIMD3(decode(p.x), decode(p.y), decode(p.z))
        // BT.2020 → BT.709 primaries (linear).
        var rgb = SIMD3<Float>(
            1.6605 * lin.x - 0.5876 * lin.y - 0.0728 * lin.z,
            -0.1246 * lin.x + 1.1329 * lin.y - 0.0083 * lin.z,
            -0.0182 * lin.x - 0.1006 * lin.y + 1.1187 * lin.z)
        // Gamut compression: colours outside Rec.709 are pulled towards grey instead of clipping
        // (keeps hue, avoids harsh neon edges on saturated lights and flowers).
        let y = max(luma(rgb), 0)
        let mn = rgb.min()
        if mn < 0 { rgb = y > 0 ? SIMD3(repeating: y) + (rgb - y) * (y / (y - mn)) : .zero }
        rgb = rgb.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 1000)) * 0.72
        // Filmic tone map (ACES approximation): soft shoulder for the highlights log keeps.
        let num = rgb * (rgb * 2.51 + 0.03)
        let den = rgb * (rgb * 2.43 + 0.59) + 0.14
        let disp = (num / den).clamped(lowerBound: .zero, upperBound: .one)
        // Rec.709 encoding (matches the colour space the result is declared in).
        func oetf(_ l: Float) -> Float { l < 0.018 ? 4.5 * l : 1.099 * powf(l, 0.45) - 0.099 }
        return SIMD3(oetf(disp.x), oetf(disp.y), oetf(disp.z))
    }
}
