import Foundation
import AVFoundation
import VideoToolbox
import CoreMedia

struct VideoSettings {
    var useQuality: Bool      // constant quality (like HandBrake RF) vs. average bitrate
    var quality: Int          // 1...100
    var bitrateKbps: Int
    var maxHeight: Int        // 0 = keep source resolution
    var audioAAC: Bool        // true: AAC re-encode, false: copy audio untouched
    var audioKbps: Int
    var keepMetadata: Bool
    var grade: ColorGrade? = nil   // color correction / LUT applied to every frame (nil = untouched)
}

/// H.265 (HEVC) transcoding via AVFoundation / VideoToolbox (hardware encoder on Apple Silicon).
enum VideoCompressor {

    static func compress(src: URL, dst: URL, settings: VideoSettings,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        do {
            try await encode(src: src, dst: dst, settings: settings, progress: progress)
        } catch {
            // Some encoders reject constant-quality mode: retry once with an average bitrate.
            guard settings.useQuality else { throw error }
            try? FileManager.default.removeItem(at: dst)
            var s = settings
            s.useQuality = false
            s.bitrateKbps = await fallbackBitrate(src, default: settings.bitrateKbps)
            try await encode(src: src, dst: dst, settings: s, progress: progress)
        }
    }

    private static func fallbackBitrate(_ src: URL, default d: Int) async -> Int {
        let asset = AVURLAsset(url: src)
        guard let t = try? await asset.loadTracks(withMediaType: .video).first,
              let rate = try? await t.load(.estimatedDataRate), rate > 0 else { return d }
        return min(max(Int(rate * 0.5 / 1000), 1000), 50000)
    }

    // MARK: - Encode

    private static func encode(src: URL, dst: URL, settings s: VideoSettings,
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
        var hdr = transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)

        // Color correction is rendered through Core Image in SDR Rec.709.
        let grading = s.grade != nil
        if grading {
            hdr = false
            primaries = AVVideoColorPrimaries_ITU_R_709_2
            transfer = AVVideoTransferFunction_ITU_R_709_2
            matrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }

        // Output size. Without grading: encoded orientation (rotation is kept via the track transform).
        // With grading the composition renders upright frames, so the display size is used.
        let shown = natural.applying(transform)
        let displayW = abs(shown.width), displayH = abs(shown.height)
        var width = Int(natural.width), height = Int(natural.height)
        if grading { width = Int(displayW); height = Int(displayH) }
        var scaled = false
        if s.maxHeight > 0, Int(displayH) > s.maxHeight {
            let k = CGFloat(s.maxHeight) / displayH
            if grading {
                width = max(2, Int((displayW * k / 2).rounded()) * 2)
                height = max(2, Int((displayH * k / 2).rounded()) * 2)
            } else {
                width = max(2, Int((natural.width * k / 2).rounded()) * 2)
                height = max(2, Int((natural.height * k / 2).rounded()) * 2)
                scaled = true
            }
        }

        // Reader
        let reader = try AVAssetReader(asset: asset)
        let pixelFormat = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                              : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let pixelSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        let vOut: AVAssetReaderOutput
        if let grade = s.grade {
            let composition = GradeProcessor.makeComposition(asset: asset,
                                                             target: CGSize(width: width, height: height)) { (grade, false) }
            let o = AVAssetReaderVideoCompositionOutput(videoTracks: [vTrack], videoSettings: pixelSettings)
            o.videoComposition = composition
            vOut = o
        } else {
            vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: pixelSettings)
        }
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
            (hdr ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String

        var vSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: comp,
        ]
        if scaled { vSettings[AVVideoScalingModeKey] = AVVideoScalingModeResizeAspect }
        if let p = primaries, let t = transfer, let m = matrix {
            vSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: p,
                AVVideoTransferFunctionKey: t,
                AVVideoYCbCrMatrixKey: m,
            ]
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = false
        vIn.transform = grading ? .identity : transform
        guard writer.canAdd(vIn) else { throw CompressError(message: "HEVC-кодирование недоступно") }
        writer.add(vIn)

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
                    if !input.append(sample) {
                        input.markAsFinished(); group.leave(); return
                    }
                }
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            group.notify(queue: .global()) {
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
