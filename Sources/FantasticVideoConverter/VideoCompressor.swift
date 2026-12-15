import Foundation
import AVFoundation
import VideoToolbox
import CoreMedia
import CoreImage

struct VideoSettings {
    var useQuality: Bool      // constant quality (like HandBrake RF) vs. average bitrate
    var quality: Int          // 1...100
    var bitrateKbps: Int
    var maxHeight: Int        // 0 = keep source resolution
    var audioAAC: Bool        // true: AAC re-encode, false: copy audio untouched
    var audioKbps: Int
    var keepMetadata: Bool
}

/// H.265 (HEVC) transcoding via AVFoundation / VideoToolbox (hardware encoder on Apple Silicon).
enum VideoCompressor {

    /// BT.2020 or log footage (e.g. Apple Log): decoded and encoded in 10 bit to avoid banding.
    static func isWideOrLog(primaries: String?, transfer: String?) -> Bool {
        primaries == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
            || (transfer?.lowercased().contains("log") ?? false)
    }

    /// Transfer function tag of the first video track (nil when untagged).
    static func transferFunction(_ url: URL) async -> String? {
        guard let t = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let fd = try? await t.load(.formatDescriptions).first,
              let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] else { return nil }
        return ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
    }

    static func compress(src: URL, dst: URL, settings: VideoSettings, grader: ColorGrader? = nil,
                         logInput: Bool = false,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        do {
            try await encode(src: src, dst: dst, settings: settings, grader: grader, logInput: logInput,
                             progress: progress)
        } catch {
            // Some encoders reject constant-quality mode: retry once with an average bitrate.
            guard settings.useQuality else { throw error }
            try? FileManager.default.removeItem(at: dst)
            var s = settings
            s.useQuality = false
            s.bitrateKbps = await fallbackBitrate(src, default: settings.bitrateKbps)
            try await encode(src: src, dst: dst, settings: s, grader: grader, logInput: logInput, progress: progress)
        }
    }

    private static func fallbackBitrate(_ src: URL, default d: Int) async -> Int {
        let asset = AVURLAsset(url: src)
        guard let t = try? await asset.loadTracks(withMediaType: .video).first,
              let rate = try? await t.load(.estimatedDataRate), rate > 0 else { return d }
        return min(max(Int(rate * 0.5 / 1000), 1000), 50000)
    }

    // MARK: - Encode

    private static func encode(src: URL, dst: URL, settings s: VideoSettings, grader: ColorGrader?, logInput: Bool,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: src)
        guard try await asset.load(.isReadable) else { throw CompressError(message: "Видео не читается") }
        let durationValue = try await asset.load(.duration).seconds
        let duration = max(durationValue, 0.001)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw CompressError(message: "Нет видеодорожки")
        }
        let natural = try await vTrack.load(.naturalSize)
        let transform = try await vTrack.load(.preferredTransform)
        let formats = try await vTrack.load(.formatDescriptions)

        // Color tags (kept as-is) and HDR detection.
        var primaries: String?, transfer: String?, matrix: String?
        if let fd = formats.first, let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] {
            primaries = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
            transfer = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            matrix = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        }
        let hdr = transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        let tenBit = hdr || logInput || isWideOrLog(primaries: primaries, transfer: transfer)

        // Output size (encoded orientation; rotation is kept via the track transform).
        var width = Int(natural.width), height = Int(natural.height)
        var scaled = false
        if s.maxHeight > 0 {
            let shown = natural.applying(transform)
            let shownH = abs(shown.height)
            if Int(shownH) > s.maxHeight {
                let k = CGFloat(s.maxHeight) / shownH
                width = max(2, Int((natural.width * k / 2).rounded()) * 2)
                height = max(2, Int((natural.height * k / 2).rounded()) * 2)
                scaled = true
            }
        }

        // Reader
        let reader = try AVAssetReader(asset: asset)
        let pixelFormat = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                              : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        vOut.alwaysCopiesSampleData = false
        guard reader.canAdd(vOut) else { throw CompressError(message: "Не удалось прочитать видео") }
        reader.add(vOut)

        // Writer
        let ext = dst.pathExtension.lowercased()
        let fileType: AVFileType = ext == "mov" ? .mov : (ext == "m4v" ? .m4v : .mp4)
        let writer = try AVAssetWriter(outputURL: dst, fileType: fileType)

        var comp: [String: Any] = [:]
        if s.useQuality {
            comp[kVTCompressionPropertyKey_Quality as String] = Double(min(max(s.quality, 1), 100)) / 100.0
        } else {
            comp[AVVideoAverageBitRateKey] = s.bitrateKbps * 1000
        }
        comp[kVTCompressionPropertyKey_ProfileLevel as String] =
            (tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String

        var vSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: comp,
        ]
        // With colour correction frames are scaled by Core Image, otherwise by the encoder.
        if scaled && grader == nil { vSettings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspect }
        if grader != nil {
            // Graded frames are rendered in the source colour space: tag them explicitly (Rec.709 if untagged).
            primaries = primaries ?? (AVVideoColorPrimaries_ITU_R_709_2 as String)
            transfer = transfer ?? (AVVideoTransferFunction_ITU_R_709_2 as String)
            matrix = matrix ?? (AVVideoYCbCrMatrix_ITU_R_709_2 as String)
        }
        // A log → Rec.709 LUT changes the colour space: the file is tagged Rec.709.
        let to709 = grader != nil && (logInput || grader?.outputsRec709 == true)
        let outTags: (String?, String?, String?) = to709
            ? (AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_709_2)
            : (primaries, transfer, matrix)
        if let p = outTags.0, let t = outTags.1, let m = outTags.2 {
            vSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: p,
                AVVideoTransferFunctionKey: t,
                AVVideoYCbCrMatrixKey: m,
            ]
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = false
        vIn.transform = transform
        guard writer.canAdd(vIn) else { throw CompressError(message: "HEVC-кодирование недоступно") }
        writer.add(vIn)

        // Video frames: straight to the encoder, or through the colour grader first.
        let failure = ErrorBox()
        let appendVideo: (CMSampleBuffer) -> Bool
        if let grader {
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            let renderer = FrameRenderer(grader: grader, width: width, height: height,
                                         primaries: primaries, transfer: transfer, matrix: matrix)
            renderer.outputRec709 = to709
            renderer.inputLog = logInput
            appendVideo = { sample in
                do {
                    guard let pool = adaptor.pixelBufferPool else {
                        throw CompressError(message: "Нет пула кадров для цветокоррекции")
                    }
                    guard let frame = try renderer.render(sample, pool: pool) else { return true } // no picture
                    return adaptor.append(frame, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sample))
                } catch {
                    failure.set(error)
                    return false
                }
            }
        } else {
            appendVideo = { vIn.append($0) }
        }

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput, Bool)] = [(vOut, vIn, true)]

        // Audio: AAC (≤ 2 channels) or untouched copy.
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let fds = try await track.load(.formatDescriptions)
            var channels = 2
            var sampleRate = 48000.0
            if let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                channels = Int(asbd.mChannelsPerFrame)
                sampleRate = asbd.mSampleRate
            }
            let output: AVAssetReaderTrackOutput
            let input: AVAssetWriterInput
            if s.audioAAC && channels >= 1 && channels <= 2 {
                let rate = min(sampleRate, 48000)
                let kbps = channels == 1 ? min(s.audioKbps, 128) : s.audioKbps
                output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                    AVNumberOfChannelsKey: channels,
                    AVSampleRateKey: rate,
                ])
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: channels,
                    AVSampleRateKey: rate,
                    AVEncoderBitRateKey: kbps * 1000,
                ])
            } else {
                output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: fds.first)
            }
            output.alwaysCopiesSampleData = false
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else { continue } // skip unsupported audio tracks
            reader.add(output)
            writer.add(input)
            pairs.append((output, input, false))
        }

        if s.keepMetadata {
            writer.metadata = await collectMetadata(asset, src: src)
        }

        guard reader.startReading() else {
            throw reader.error ?? CompressError(message: "Не удалось начать чтение видео")
        }
        guard writer.startWriting() else {
            throw writer.error ?? CompressError(message: "Не удалось начать запись видео")
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        for (i, pair) in pairs.enumerated() {
            let (output, input, isVideo) = pair
            let queue = DispatchQueue(label: "fmc.pump.\(i)")
            var lastReported = 0.0
            group.enter()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else {
                        input.markAsFinished(); group.leave(); return
                    }
                    if isVideo {
                        let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                        let f = min(max(t / duration, 0), 1)
                        if f - lastReported >= 0.01 { lastReported = f; progress(f) }
                    }
                    let ok = autoreleasepool { isVideo ? appendVideo(sample) : input.append(sample) }
                    if !ok {
                        input.markAsFinished(); group.leave(); return
                    }
                }
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            group.notify(queue: .global()) {
                if let error = failure.error {
                    reader.cancelReading()
                    writer.cancelWriting()
                    cont.resume(throwing: error)
                    return
                }
                if reader.status == .failed {
                    writer.cancelWriting()
                    cont.resume(throwing: reader.error ?? CompressError(message: "Ошибка чтения видео"))
                    return
                }
                writer.finishWriting {
                    if writer.status == .completed {
                        cont.resume()
                    } else {
                        cont.resume(throwing: writer.error ?? CompressError(message: "Ошибка записи видео"))
                    }
                }
            }
        }
        progress(1)
    }

    // MARK: - Metadata (tags, creation date, GPS, make/model …)

    private static func collectMetadata(_ asset: AVURLAsset, src: URL) async -> [AVMetadataItem] {
        var raw: [AVMetadataItem] = []
        if let m = try? await asset.load(.metadata) { raw += m }
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for f in formats {
                if let m = try? await asset.loadMetadata(for: f) { raw += m }
            }
        }

        // Only key spaces that MOV/MP4 writers accept (QuickTime, user data, iTunes, ISO).
        let allowed = ["mdta/", "udta/", "itsk/", "uiso/"]
        var out: [AVMetadataItem] = []
        var seen = Set<String>()
        for item in raw {
            guard let id = item.identifier?.rawValue,
                  allowed.contains(where: { id.hasPrefix($0) }),
                  let value = try? await item.load(.value) else { continue }
            let dataType: String? = item.dataType
            if id.hasPrefix("mdta/") && dataType == nil { continue }
            let key = id + "|" + "\(value)"
            guard seen.insert(key).inserted else { continue }
            let m = AVMutableMetadataItem()
            m.identifier = item.identifier
            m.value = value
            if let dt = dataType { m.dataType = dt }
            out.append(m)
        }

        // Make sure the original creation date survives even if the source had no QuickTime date tag.
        let hasDate = out.contains { $0.identifier == .quickTimeMetadataCreationDate }
        if !hasDate {
            var date: Date?
            if let item = try? await asset.load(.creationDate) {
                date = try? await item.load(.dateValue)
            }
            if date == nil {
                date = (try? FileManager.default.attributesOfItem(atPath: src.path))?[.creationDate] as? Date
            }
            if let date {
                let m = AVMutableMetadataItem()
                m.identifier = .quickTimeMetadataCreationDate
                m.dataType = "com.apple.metadata.datatype.UTF-8"
                m.value = ISO8601DateFormatter().string(from: date) as NSString
                out.append(m)
            }
        }
        return out
    }
}

/// Thread-safe holder for an error raised inside the encoding queues.
final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?
    var error: Error? { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ e: Error) { lock.lock(); if stored == nil { stored = e }; lock.unlock() }
}

/// Renders decoded frames through the colour grader into encoder-ready pixel buffers (scaling if needed).
final class FrameRenderer: @unchecked Sendable {
    private let grader: ColorGrader
    private let width: Int, height: Int
    private let attachments: [CFString: CFString]
    var outputRec709 = false
    var inputLog = false       // source is Apple Log: converted to Rec.709 before grading
    private let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])

    init(grader: ColorGrader, width: Int, height: Int, primaries: String?, transfer: String?, matrix: String?) {
        self.grader = grader
        self.width = width
        self.height = height
        var a: [CFString: CFString] = [:]
        if let p = primaries { a[kCVImageBufferColorPrimariesKey] = p as CFString }
        if let t = transfer { a[kCVImageBufferTransferFunctionKey] = t as CFString }
        if let m = matrix { a[kCVImageBufferYCbCrMatrixKey] = m as CFString }
        attachments = a
    }

    func render(_ sample: CMSampleBuffer, pool: CVPixelBufferPool) throws -> CVPixelBuffer? {
        guard let src = CMSampleBufferGetImageBuffer(sample) else { return nil }
        // Make sure Core Image knows the source colour space (untagged video is treated as Rec.709).
        Self.tag(src, attachments)
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let dst = out else { throw CompressError(message: "Не удалось создать кадр") }
        CVBufferPropagateAttachments(src, dst)
        if outputRec709 {
            CVBufferSetAttachment(dst, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(dst, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(dst, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }

        let colorSpace = inputLog ? ColorGrader.rec709 : Self.colorSpace(of: src)
        var image = inputLog ? LogInput.convert(LogInput.raw(src), ev: grader.settings.logExposure) : CIImage(cvPixelBuffer: src)
        let sx = CGFloat(width) / image.extent.width, sy = CGFloat(height) / image.extent.height
        if abs(sx - 1) > 0.0001 || abs(sy - 1) > 0.0001 {
            if let f = CIFilter(name: "CILanczosScaleTransform") {
                f.setValue(image, forKey: kCIInputImageKey)
                f.setValue(sy, forKey: kCIInputScaleKey)
                f.setValue(sx / sy, forKey: kCIInputAspectRatioKey)
                image = f.outputImage ?? image
            }
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x,
                                                            y: -image.extent.origin.y))
        }
        let graded = grader.apply(image, sourceSpace: colorSpace)
        context.render(graded, to: dst, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: grader.outputSpace(for: colorSpace))
        return dst
    }

    /// Adds colour tags the decoded buffer lacks (keeps the ones it has).
    static func tag(_ buffer: CVPixelBuffer, _ attachments: [CFString: CFString]) {
        for (k, v) in attachments where CVBufferCopyAttachment(buffer, k, nil) == nil {
            CVBufferSetAttachment(buffer, k, v, .shouldPropagate)
        }
    }

    static func colorSpace(of buffer: CVPixelBuffer) -> CGColorSpace {
        if let att = CVBufferCopyAttachments(buffer, .shouldPropagate),
           let cs = CVImageBufferCreateColorSpaceFromAttachments(att)?.takeRetainedValue() {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
    }
}
