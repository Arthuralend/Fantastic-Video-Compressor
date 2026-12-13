import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

struct ContentView: View {
    enum Tab { case encoding, color }

    @StateObject private var proc = Processor.shared
    @StateObject private var luts = LUTStore.shared

    @AppStorage(Prefs.vUseQualityKey) private var vUseQ = true
    @AppStorage(Prefs.vQualityKey) private var vQ = 65
    @AppStorage(Prefs.vBitrateKey) private var vBitrate = 5000
    @AppStorage(Prefs.vMaxHeightKey) private var vMaxH = 0
    @AppStorage(Prefs.aAACKey) private var aAAC = true
    @AppStorage(Prefs.aKbpsKey) private var aKbps = 160
    @AppStorage(Prefs.vMetaKey) private var vMeta = true
    @AppStorage(Prefs.outReplaceKey) private var replaceOriginal = true

    @AppStorage(Prefs.cExposureKey) private var cExposure = 0.0
    @AppStorage(Prefs.cContrastKey) private var cContrast = 0.0
    @AppStorage(Prefs.cHighlightsKey) private var cHighlights = 0.0
    @AppStorage(Prefs.cShadowsKey) private var cShadows = 0.0
    @AppStorage(Prefs.cSaturationKey) private var cSaturation = 0.0
    @AppStorage(Prefs.cVibranceKey) private var cVibrance = 0.0
    @AppStorage(Prefs.cTemperatureKey) private var cTemperature = 0.0
    @AppStorage(Prefs.cTintKey) private var cTint = 0.0
    @AppStorage(Prefs.cLUTKey) private var cLUT = ""
    @AppStorage(Prefs.cLUTIntensityKey) private var cLUTIntensity = 100.0

    @State private var targeted = false
    @State private var tab: Tab = .encoding

    private var color: ColorSettings {
        ColorSettings(exposure: cExposure, contrast: cContrast, highlights: cHighlights, shadows: cShadows,
                      saturation: cSaturation, vibrance: cVibrance, temperature: cTemperature, tint: cTint,
                      lutName: cLUT, lutIntensity: cLUTIntensity)
    }

    var body: some View {
        VStack(spacing: 12) {
            dropZone
            Picker("", selection: $tab) {
                Text("Кодирование").tag(Tab.encoding)
                Text(color.isNeutral ? "Цвет и LUT" : "Цвет и LUT ●").tag(Tab.color)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            ScrollView {
                Group {
                    switch tab {
                    case .encoding: encodingSettings
                    case .color: colorSettings
                    }
                }
                .padding(.trailing, 4)
            }
            .layoutPriority(1)
            if !proc.items.isEmpty { results.frame(minHeight: 160) }
        }
        .padding(16)
        .dropDestination(for: URL.self) { urls, _ in
            proc.add(urls); return true
        } isTargeted: { targeted = $0 }
        .onAppear {
            if !cLUT.isEmpty && !luts.names.contains(cLUT) { cLUT = "" } // LUT removed outside the app
        }
    }

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8]))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
                .background(targeted ? Color.accentColor.opacity(0.08) : .clear)
            VStack(spacing: 6) {
                Image(systemName: "film.stack").font(.system(size: 32))
                Text("Перетащите видео или папки сюда").font(.headline)
                Text(dropHint)
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding()
        }
        .frame(height: 130)
    }

    private var dropHint: String {
        var s = "MP4 · MOV · M4V → H.265 (HEVC), аппаратно на Apple Silicon. "
        s += replaceOriginal ? "Оригинал уйдёт в Корзину." : "Результат сохранится рядом: «имя_converted»."
        if !color.isNeutral { s += "\nЦветокоррекция включена" + (color.hasLUT ? " · LUT: \(cLUT)" : "") }
        s += "\nФайлы .cube добавляются в библиотеку LUT."
        return s
    }

    // MARK: - Encoding

    private var encodingSettings: some View {
        VStack(spacing: 10) {
            GroupBox("Видео — H.265 (HEVC)") {
                VStack(spacing: 4) {
                    Picker("Режим", selection: $vUseQ) {
                        Text("Постоянное качество").tag(true)
                        Text("Средний битрейт").tag(false)
                    }.pickerStyle(.segmented)
                    if vUseQ {
                        slider("Качество", $vQ, 1...100)
                    } else {
                        slider("Битрейт, кбит/с", $vBitrate, 500...50000, step: 100, valueWidth: 56)
                    }
                    Picker("Макс. высота", selection: $vMaxH) {
                        Text("Как в исходнике").tag(0)
                        Text("2160p (4K)").tag(2160)
                        Text("1440p").tag(1440)
                        Text("1080p").tag(1080)
                        Text("720p").tag(720)
                        Text("480p").tag(480)
                    }
                    Picker("Звук", selection: $aAAC) {
                        Text("AAC (как в HandBrake)").tag(true)
                        Text("Без перекодирования").tag(false)
                    }
                    if aAAC { slider("AAC, кбит/с", $aKbps, 64...320, step: 32, valueWidth: 40) }
                    Toggle("Сохранять теги и метаданные (дата создания, GPS, камера…)", isOn: $vMeta)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            GroupBox("Результат") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Файл", selection: $replaceOriginal) {
                        Text("Заменить оригинал (оригинал — в Корзину)").tag(true)
                        Text("Сохранить копию рядом (_converted)").tag(false)
                    }
                    Text(replaceOriginal
                         ? "Без цветокоррекции файл заменяется, только если стал меньше."
                         : "Оригинал не изменяется.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Colour

    private var colorSettings: some View {
        VStack(spacing: 10) {
            GroupBox("LUT (.cube)") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker("LUT", selection: $cLUT) {
                            Text("Без LUT").tag("")
                            if !luts.names.isEmpty { Divider() }
                            ForEach(luts.names, id: \.self) { Text($0).tag($0) }
                        }
                        Button { importLUTs() } label: { Label("Добавить…", systemImage: "plus") }
                        Button {
                            let name = cLUT
                            cLUT = ""
                            luts.remove(name)
                        } label: { Image(systemName: "trash") }
                            .help("Удалить выбранный LUT из библиотеки (в Корзину)")
                            .disabled(cLUT.isEmpty)
                        Button { luts.revealFolder() } label: { Image(systemName: "folder") }
                            .help("Открыть папку с LUT")
                    }
                    if !cLUT.isEmpty {
                        dslider("Интенсивность", $cLUTIntensity, 0...100, neutral: 100) { String(format: "%.0f%%", $0) }
                    }
                    if let msg = luts.message {
                        Text(msg).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("Поддерживаются 3D и 1D .cube (Adobe / DaVinci Resolve). LUT применяется после базовой коррекции, в цветовом пространстве видео (Rec.709, HLG, PQ).")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GroupBox("Базовая коррекция") {
                VStack(spacing: 4) {
                    dslider("Экспозиция", $cExposure, -2...2, step: 0.05) { String(format: "%+.2f EV", $0) }
                    dslider("Контраст", $cContrast, -100...100)
                    dslider("Света", $cHighlights, 0...100) { String(format: "−%.0f", $0) }
                    dslider("Тени", $cShadows, -100...100)
                    dslider("Насыщенность", $cSaturation, -100...100)
                    dslider("Красочность", $cVibrance, -100...100)
                    dslider("Температура", $cTemperature, -100...100)
                    dslider("Оттенок", $cTint, -100...100)
                    HStack {
                        Text("Двойной щелчок по названию — сброс параметра")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Сбросить всё") { resetColor() }.disabled(!color.hasAdjustments && cLUT.isEmpty)
                    }
                }
            }
            GroupBox("Предпросмотр") {
                PreviewPane(settings: color)
            }
        }
    }

    private func resetColor() {
        cExposure = 0; cContrast = 0; cHighlights = 0; cShadows = 0
        cSaturation = 0; cVibrance = 0; cTemperature = 0; cTint = 0
        cLUT = ""; cLUTIntensity = 100
    }

    private func importLUTs() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let cube = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cube] }
        panel.message = "Выберите LUT-файлы (.cube)"
        guard panel.runModal() == .OK else { return }
        let added = luts.importFiles(panel.urls)
        if let first = added.first { cLUT = first }
    }

    // MARK: - Controls

    private func slider(_ title: String, _ v: Binding<Int>, _ r: ClosedRange<Int>,
                        step: Double = 1, valueWidth: CGFloat = 32) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0) }),
                   in: Double(r.lowerBound)...Double(r.upperBound), step: step)
            Text("\(v.wrappedValue)").monospacedDigit().frame(width: valueWidth, alignment: .trailing)
        }
    }

    private func dslider(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, step: Double = 1,
                         neutral: Double = 0,
                         format: @escaping (Double) -> String = { String(format: "%+.0f", $0) }) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
                .foregroundStyle(v.wrappedValue == neutral ? Color.primary : Color.accentColor)
                .onTapGesture(count: 2) { v.wrappedValue = neutral }
            Slider(value: v, in: r, step: step)
            Text(v.wrappedValue == 0 && neutral == 0 ? "0" : format(v.wrappedValue))
                .monospacedDigit().frame(width: 70, alignment: .trailing)
        }
    }

    // MARK: - Results

    private var results: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Сэкономлено: \(fmt(proc.savedBytes))").font(.subheadline.bold())
                Spacer()
                Button("Очистить") { proc.clear() }.disabled(proc.busy)
            }
            List(proc.items) { item in
                HStack {
                    Image(systemName: "film").foregroundStyle(.secondary)
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    status(item)
                }
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder private func status(_ item: Item) -> some View {
        switch item.status {
        case .waiting: Text("в очереди").foregroundStyle(.secondary)
        case .working:
            if let p = item.progress {
                ProgressView(value: p).frame(width: 90)
                Text("\(Int(p * 100))%").monospacedDigit().foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        case let .done(b, a, saved):
            let pct = (a - b) * 100 / max(b, 1)
            Text("\(fmt(b)) → \(fmt(a))  \(pct > 0 ? "+" : "")\(pct)%")
                .foregroundStyle(a <= b ? Color.green : Color.orange)
            if let saved {
                Button { NSWorkspace.shared.activateFileViewerSelecting([saved]) } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Показать \(saved.lastPathComponent) в Finder")
            }
        case let .skipped(w): Text(w).foregroundStyle(.secondary)
        case let .failed(m): Text(m).foregroundStyle(.red).lineLimit(1).help(m)
        }
    }

    private func fmt(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
}

// MARK: - Preview

/// Shows one frame of a chosen video with the current colour settings applied.
struct PreviewPane: View {
    let settings: ColorSettings

    @State private var videoURL: URL?
    @State private var position = 0.5
    @State private var frame: CGImage?
    @State private var frameID = 0
    @State private var rendered: CGImage?
    @State private var showOriginal = false
    @State private var error: String?

    private struct RenderKey: Equatable {
        let settings: ColorSettings, frameID: Int, original: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Выбрать видео…") { chooseVideo() }
                if let videoURL {
                    Text(videoURL.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if frame != nil {
                    Toggle("Оригинал", isOn: $showOriginal).toggleStyle(.button)
                        .help("Сравнить с исходным кадром")
                }
            }
            if videoURL != nil {
                HStack {
                    Text("Кадр").frame(width: 110, alignment: .leading)
                    Slider(value: $position, in: 0...1)
                }
            }
            ZStack {
                Rectangle().fill(Color.black.opacity(0.85))
                if let img = rendered ?? frame {
                    Image(decorative: img, scale: 1).resizable().scaledToFit()
                } else {
                    Text(error ?? "Выберите видео, чтобы увидеть результат цветокоррекции")
                        .font(.caption).foregroundStyle(.secondary).padding()
                }
            }
            .frame(height: 240)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if let error, frame != nil { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .task(id: FrameKey(url: videoURL, position: position)) { await loadFrame() }
        .task(id: RenderKey(settings: settings, frameID: frameID, original: showOriginal)) { await render() }
    }

    private struct FrameKey: Equatable { let url: URL?, position: Double }

    private func chooseVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.message = "Видео для предпросмотра цветокоррекции"
        if panel.runModal() == .OK, let u = panel.url { videoURL = u }
    }

    private func loadFrame() async {
        guard let url = videoURL else { return }
        try? await Task.sleep(nanoseconds: 120_000_000) // debounce while the slider moves
        if Task.isCancelled { return }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1280, height: 1280)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        do {
            let duration = try await asset.load(.duration)
            let t = CMTimeMultiplyByFloat64(duration, multiplier: min(max(position, 0), 0.999))
            let (img, _) = try await gen.image(at: t)
            if Task.isCancelled { return }
            frame = img
            frameID += 1
            error = nil
        } catch {
            self.error = "Не удалось получить кадр: \(error.localizedDescription)"
        }
    }

    private func render() async {
        guard let frame else { rendered = nil; return }
        if showOriginal || settings.isNeutral { rendered = frame; return }
        let s = settings
        let result: Result<CGImage, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let grader = try ColorGrader(s)
                let space = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
                let out = grader.apply(CIImage(cgImage: frame), lutSpace: space)
                guard let cg = PreviewRenderer.context.createCGImage(out, from: out.extent) else {
                    throw CompressError(message: "Не удалось отрисовать кадр")
                }
                return .success(cg)
            } catch {
                return .failure(error)
            }
        }.value
        if Task.isCancelled { return }
        switch result {
        case let .success(img): rendered = img; error = nil
        case let .failure(e): rendered = frame; error = e.localizedDescription
        }
    }
}

private enum PreviewRenderer {
    static let context = CIContext(options: [.workingFormat: CIFormat.RGBAh])
}
