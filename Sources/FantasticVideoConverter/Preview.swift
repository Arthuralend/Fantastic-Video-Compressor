import Foundation
import AVFoundation
import CoreImage
import ImageIO

/// A decoded preview frame: the same pixels and colour space the encoder works with.
final class PreviewSource: @unchecked Sendable {
    let image: CIImage          // upright, downscaled, origin at 0,0
    let colorSpace: CGColorSpace // the video's own space (LUTs are applied in it, like on export)
    let duration: Double
    let isHDR: Bool

    init(image: CIImage, colorSpace: CGColorSpace, duration: Double, isHDR: Bool) {
        self.image = image
        self.colorSpace = colorSpace
        self.duration = duration
        self.isHDR = isHDR
    }

    /// Decodes the video frame at `fraction` (0…1) with AVAssetReader, exactly like the export does.
    static func decode(_ url: URL, at fraction: Double, maxSide: CGFloat = 1920) async throws -> PreviewSource {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CompressError(message: "Нет видеодорожки")
        }
        let transform = try await track.load(.preferredTransform)
        let formats = try await track.load(.formatDescriptions)

        var tags: [CFString: CFString] = [:]
        var hdr = false, tenBit = false
        if let fd = formats.first, let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] {
            let p = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
            let t = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            let m = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
            if let p { tags[kCVImageBufferColorPrimariesKey] = p as CFString }
            if let t { tags[kCVImageBufferTransferFunctionKey] = t as CFString }
            if let m { tags[kCVImageBufferYCbCrMatrixKey] = m as CFString }
            hdr = t == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
                || t == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            tenBit = hdr || VideoCompressor.isWideOrLog(primaries: p, transfer: t)
        }
        tags[kCVImageBufferColorPrimariesKey] = tags[kCVImageBufferColorPrimariesKey] ?? kCVImageBufferColorPrimaries_ITU_R_709_2
        tags[kCVImageBufferTransferFunctionKey] = tags[kCVImageBufferTransferFunctionKey] ?? kCVImageBufferTransferFunction_ITU_R_709_2
        tags[kCVImageBufferYCbCrMatrixKey] = tags[kCVImageBufferYCbCrMatrixKey] ?? kCVImageBufferYCbCrMatrix_ITU_R_709_2

        let start = CMTimeMultiplyByFloat64(duration, multiplier: min(max(fraction, 0), 0.995))
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)
        let pixelFormat = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                              : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard reader.canAdd(output) else { throw CompressError(message: "Не удалось прочитать видео") }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? CompressError(message: "Не удалось начать чтение видео")
        }
        var buffer: CVPixelBuffer?
        while buffer == nil, let sample = output.copyNextSampleBuffer() {
            buffer = CMSampleBufferGetImageBuffer(sample)
        }
        reader.cancelReading()
        guard let pb = buffer else { throw reader.error ?? CompressError(message: "Кадр не найден") }

        FrameRenderer.tag(pb, tags)
        let space = FrameRenderer.colorSpace(of: pb)
        var image = CIImage(cvPixelBuffer: pb).oriented(orientation(of: transform))
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let k = min(1, maxSide / max(image.extent.width, image.extent.height))
        if k < 1 { image = image.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
        return PreviewSource(image: image, colorSpace: space, duration: duration.seconds, isHDR: hdr)
    }

    /// Rotation stored in the track's preferred transform.
    private static func orientation(of t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a, t.b, t.c, t.d) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        default: return .up
        }
    }

    // MARK: - Rendering for display

    private static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

    /// Renders "before" and "after" through the same Core Image path so they differ only by the grade.
    func render(_ settings: ColorSettings, auto: AutoGrade? = nil) throws -> (before: CGImage, after: CGImage?) {
        let display = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let extent = image.extent.integral
        guard let before = Self.context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: display) else {
            throw CompressError(message: "Не удалось отрисовать кадр")
        }
        if settings.isNeutral { return (before, nil) }
        let graded = try ColorGrader(settings, auto: auto).apply(image, sourceSpace: colorSpace)
        let after = Self.context.createCGImage(graded, from: extent, format: .RGBA8, colorSpace: display)
        return (before, after)
    }
}
