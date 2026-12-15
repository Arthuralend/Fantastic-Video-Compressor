import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

// MARK: - Root

struct ContentView: View {
    enum Page: Hashable { case queue, encoding, color }

    @StateObject private var proc = Processor.shared
    @StateObject private var luts = LUTStore.shared
    @State private var page: Page? = .queue
    @State private var targeted = false
    private var color = ColorPrefs()

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            switch page ?? .queue {
            case .queue: QueuePage()
            case .encoding: EncodingPage()
            case .color: ColorPage()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            if urls.contains(where: { !LUTFiles.isLUT($0) }) { page = .queue }
            else { page = .color }
            proc.add(urls)
            return true
        } isTargeted: { targeted = $0 }
        .overlay { if targeted { DropOverlay() } }
        .animation(.easeOut(duration: 0.15), value: targeted)
        .onAppear {
            if !color.lut.isEmpty && !luts.names.contains(color.lut) { color.lut = "" } // removed outside the app
            if !color.lut2.isEmpty && !luts.names.contains(color.lut2) { color.lut2 = "" }
        }
    }

    private var sidebar: some View {
        List(selection: $page) {
            Section("Файлы") {
                Label("Очередь", systemImage: "tray.full")
                    .badge(proc.items.count)
                    .tag(Page.queue)
            }
            Section("Настройки") {
                Label("Кодирование", systemImage: "slider.horizontal.3")
                    .tag(Page.encoding)
                Label {
                    HStack {
                        Text("Цвет и LUT")
                        if !color.settings.isNeutral {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        }
                    }
                } icon: { Image(systemName: "camera.filters") }
                    .tag(Page.color)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        .safeAreaInset(edge: .bottom) { sidebarFooter }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            let working = proc.items.filter { if case .working = $0.status { return true }; return false }
            if !working.isEmpty {
                Text(working.count == 1 ? working[0].url.lastPathComponent : "Обработка: \(working.count) файла(ов)")
                    .font(.caption).lineLimit(1).truncationMode(.middle)
                let total = working.reduce(0.0) { $0 + ($1.progress ?? 0) } / Double(working.count)
                ProgressView(value: total).controlSize(.small)
            }
            HStack(spacing: 6) {
                Image(systemName: "externaldrive.badge.checkmark").foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Сэкономлено").font(.caption2).foregroundStyle(.secondary)
                    Text(formatBytes(proc.savedBytes)).font(.callout.weight(.semibold)).monospacedDigit()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(10)
    }
}

/// All colour-correction preferences as one SwiftUI property.
struct ColorPrefs: DynamicProperty {
    @AppStorage(Prefs.cExposureKey) var exposure = 0.0
    @AppStorage(Prefs.cContrastKey) var contrast = 0.0
    @AppStorage(Prefs.cHighlightsKey) var highlights = 0.0
    @AppStorage(Prefs.cShadowsKey) var shadows = 0.0
    @AppStorage(Prefs.cSaturationKey) var saturation = 0.0
    @AppStorage(Prefs.cVibranceKey) var vibrance = 0.0
    @AppStorage(Prefs.cTemperatureKey) var temperature = 0.0
    @AppStorage(Prefs.cTintKey) var tint = 0.0
    @AppStorage(Prefs.cLUTKey) var lut = ""
    @AppStorage(Prefs.cLUTIntensityKey) var lutIntensity = 100.0
    @AppStorage(Prefs.cSaveVariantKey) var saveVariant = true
    @AppStorage(Prefs.cLUTTo709Key) var lutTo709 = false
    @AppStorage(Prefs.cAutoKey) var auto = false
    @AppStorage(Prefs.cAutoStrengthKey) var autoStrength = 85.0
    @AppStorage(Prefs.cLogKey) var logMode = 0
    @AppStorage(Prefs.cLUT2Key) var lut2 = ""
    @AppStorage(Prefs.cLUT2IntensityKey) var lut2Intensity = 100.0

    var settings: ColorSettings {
        ColorSettings(exposure: exposure, contrast: contrast, highlights: highlights, shadows: shadows,
                      saturation: saturation, vibrance: vibrance, temperature: temperature, tint: tint,
                      lutName: lut, lutIntensity: lutIntensity, lutTo709: lutTo709,
                      lut2Name: lut2, lut2Intensity: lut2Intensity,
                      autoEnabled: auto, autoStrength: autoStrength, logMode: logMode)
    }

    func resetAdjustments() {
        exposure = 0; contrast = 0; highlights = 0; shadows = 0
        saturation = 0; vibrance = 0; temperature = 0; tint = 0
    }
}

private struct DropOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                .padding(24)
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 44, weight: .light))
                    .foregroundStyle(Color.accentColor)
                Text("Отпустите, чтобы добавить").font(.title2.weight(.semibold))
                Text("Видео и папки — в очередь, файлы .cube — в библиотеку LUT")
                    .foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

// MARK: - Queue

private struct QueuePage: View {
    @StateObject private var proc = Processor.shared
    @AppStorage(Prefs.outReplaceKey) private var replaceOriginal = true
    @AppStorage(Prefs.vUseQualityKey) private var vUseQ = true
    @AppStorage(Prefs.vQualityKey) private var vQ = 65
    @AppStorage(Prefs.vBitrateKey) private var vBitrate = 5000
    @AppStorage(Prefs.vMaxHeightKey) private var vMaxH = 0
    private var color = ColorPrefs()

    var body: some View {
        VStack(spacing: 0) {
            if proc.items.isEmpty {
                emptyState
            } else {
                summary
                Divider()
                List(proc.items) { ItemRow(item: $0) }
                    .listStyle(.inset)
            }
        }
        .navigationTitle("Очередь")
        .toolbar {
            ToolbarItemGroup {
                Button { proc.clear() } label: { Label("Очистить", systemImage: "xmark.circle") }
                    .disabled(proc.busy || proc.items.isEmpty)
                    .help("Убрать завершённые из списка")
                Button { addFiles() } label: { Label("Добавить", systemImage: "plus") }
                    .help("Добавить видео или папки")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(LinearGradient(colors: [.purple.opacity(0.35), .blue.opacity(0.35)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 120, height: 120)
                Image(systemName: "film.stack").font(.system(size: 50, weight: .light))
            }
            VStack(spacing: 6) {
                Text("Перетащите видео или папки").font(.title2.weight(.semibold))
                Text("MP4 · MOV · M4V → H.265 (HEVC), аппаратно на Apple Silicon")
                    .foregroundStyle(.secondary)
            }
            Button { addFiles() } label: { Label("Выбрать файлы…", systemImage: "plus") }
                .buttonStyle(.borderedProminent).controlSize(.large)
            chips
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summary: some View {
        let done = proc.items.filter { if case .done = $0.status { return true }; return false }.count
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Готово \(done) из \(proc.items.count)").font(.headline)
                Text("Сэкономлено \(formatBytes(proc.savedBytes))").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            chips
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var chips: some View {
        HStack(spacing: 6) {
            Chip(text: vUseQ ? "HEVC · качество \(vQ)" : "HEVC · \(vBitrate) кбит/с", systemImage: "film")
            if vMaxH > 0 { Chip(text: "≤ \(vMaxH)p", systemImage: "arrow.down.right.and.arrow.up.left") }
            if !color.settings.isNeutral {
                Chip(text: color.settings.lutSummary.isEmpty ? "Цветокоррекция" : "LUT: \(color.settings.lutSummary)",
                     systemImage: "camera.filters", tint: .accentColor)
            }
            let variant = !color.settings.isNeutral && color.saveVariant
            Chip(text: variant ? "Вариант рядом (1, 2, 3…)" : (replaceOriginal ? "Заменить оригинал" : "Копия рядом"),
                 systemImage: replaceOriginal && !variant ? "arrow.triangle.2.circlepath" : "doc.on.doc")
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.movie, .folder]
        panel.message = "Выберите видео или папки для конвертации"
        if panel.runModal() == .OK { proc.add(panel.urls) }
    }
}

private struct Chip: View {
    let text: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(tint == .secondary ? Color.primary.opacity(0.8) : tint)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

private struct ItemRow: View {
    let item: Item

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(url: item.url)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent).font(.body.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                Text(item.url.deletingLastPathComponent().path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 12)
            status
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var status: some View {
        switch item.status {
        case .waiting:
            Label("В очереди", systemImage: "clock").foregroundStyle(.secondary).font(.callout)
        case .working:
            HStack(spacing: 8) {
                if let p = item.progress {
                    ProgressView(value: p).frame(width: 120)
                    Text("\(Int(p * 100))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 36)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        case let .done(b, a, saved):
            let pct = (a - b) * 100 / max(b, 1)
            HStack(spacing: 8) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(formatBytes(b)) → \(formatBytes(a))").font(.callout).monospacedDigit()
                    Text("\(pct > 0 ? "+" : "")\(pct)%").font(.caption.weight(.semibold))
                        .foregroundStyle(a <= b ? Color.green : Color.orange)
                }
                if let saved {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([saved]) } label: {
                        Image(systemName: "magnifyingglass.circle.fill").font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .help("Показать \(saved.lastPathComponent) в Finder")
                } else {
                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                }
            }
        case let .skipped(w):
            Label(w, systemImage: "minus.circle").foregroundStyle(.secondary).font(.callout)
        case let .failed(m):
            Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                .lineLimit(1).frame(maxWidth: 240, alignment: .trailing).help(m)
        }
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: 72, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: url) {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 200, height: 200)
            image = try? await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        }
    }
}

// MARK: - Encoding

private struct EncodingPage: View {
    @AppStorage(Prefs.vUseQualityKey) private var vUseQ = true
    @AppStorage(Prefs.vQualityKey) private var vQ = 65
    @AppStorage(Prefs.vBitrateKey) private var vBitrate = 5000
    @AppStorage(Prefs.vMaxHeightKey) private var vMaxH = 0
    @AppStorage(Prefs.aAACKey) private var aAAC = true
    @AppStorage(Prefs.aKbpsKey) private var aKbps = 160
    @AppStorage(Prefs.vMetaKey) private var vMeta = true
    @AppStorage(Prefs.outReplaceKey) private var replaceOriginal = true
    @AppStorage(Prefs.parallelKey) private var parallel = 2

    var body: some View {
        Form {
            Section {
                Picker("Одновременно", selection: $parallel) {
                    ForEach(1...6, id: \.self) { n in
                        Text(n == 1 ? "1 файл" : (n < 5 ? "\(n) файла" : "\(n) файлов")).tag(n)
                    }
                }
            } header: {
                Text("Очередь")
            } footer: {
                Text("Несколько видео конвертируются параллельно, новые файлы начинают обрабатываться сразу, если есть свободное место. На M1 Pro / Max / Ultra и новее два и более аппаратных кодировщика — 2–4 файла заметно быстрее; на базовом M1 обычно оптимально 2.")
            }

            Section {
                Picker("Режим", selection: $vUseQ) {
                    Text("Постоянное качество").tag(true)
                    Text("Средний битрейт").tag(false)
                }
                .pickerStyle(.segmented)
                if vUseQ {
                    IntSlider(title: "Качество", value: $vQ, range: 1...100)
                } else {
                    IntSlider(title: "Битрейт", value: $vBitrate, range: 500...50000, step: 100, unit: "кбит/с")
                }
                Picker("Макс. высота", selection: $vMaxH) {
                    Text("Как в исходнике").tag(0)
                    Text("2160p (4K)").tag(2160)
                    Text("1440p").tag(1440)
                    Text("1080p").tag(1080)
                    Text("720p").tag(720)
                    Text("480p").tag(480)
                }
            } header: {
                Text("Видео — H.265 (HEVC)")
            } footer: {
                Text("По умолчанию как в HandBrake «H.265 Apple VideoToolbox»: качество 65. Аппаратное кодирование на Apple Silicon.")
            }

            Section("Звук") {
                Picker("Кодек", selection: $aAAC) {
                    Text("AAC").tag(true)
                    Text("Без перекодирования").tag(false)
                }
                if aAAC { IntSlider(title: "Битрейт AAC", value: $aKbps, range: 64...320, step: 32, unit: "кбит/с") }
            }

            Section {
                Picker("Файл", selection: $replaceOriginal) {
                    Text("Заменить оригинал").tag(true)
                    Text("Сохранить копию рядом").tag(false)
                }
                .pickerStyle(.radioGroup)
                Toggle("Сохранять теги и метаданные", isOn: $vMeta)
            } header: {
                Text("Результат")
            } footer: {
                Text(replaceOriginal
                     ? "Оригинал уходит в Корзину. Без цветокоррекции файл заменяется, только если стал меньше."
                     : "Новый файл «имя_converted» сохраняется рядом, оригинал не меняется. Метаданные: дата создания, GPS, камера…")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Кодирование")
    }
}

// MARK: - Colour

private struct ColorPage: View {
    @StateObject private var luts = LUTStore.shared
    @StateObject private var proc = Processor.shared
    private var c = ColorPrefs()

    var body: some View {
        HSplitView {
            controls
                .frame(minWidth: 320, idealWidth: 370, maxWidth: 480)
            PreviewPane(settings: c.settings, queue: proc.items.map(\.url))
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Цвет и LUT")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    c.resetAdjustments(); c.lut = ""; c.lutIntensity = 100; c.auto = false
                    c.lut2 = ""; c.lut2Intensity = 100
                } label: { Label("Сбросить всё", systemImage: "arrow.counterclockwise") }
                    .disabled(c.settings.isNeutral && c.lut.isEmpty && c.lut2.isEmpty)
                    .help("Сбросить коррекцию и LUT")
            }
        }
    }

    private var lutConverts709: Bool {
        !c.lut.isEmpty && (try? LUTFiles.load(c.lut))?.outputsRec709 == true
    }

    private var controls: some View {
        Form {
            Section {
                Picker("Apple Log", selection: c.$logMode) {
                    Text("Определять автоматически").tag(0)
                    Text("Всегда считать Apple Log").tag(1)
                    Text("Не преобразовывать").tag(2)
                }
            } header: {
                Text("Исходник — iPhone 15 Pro и новее")
            } footer: {
                Text(c.logMode == 2
                     ? "Log-видео обрабатывается как есть — выбирайте, если используете свой технический LUT для Apple Log (и включите «LUT переводит log в Rec.709»)."
                     : "Apple Log сначала переводится в Rec.709 (кривая Apple Log, гамут BT.2020 → 709 с мягким сжатием, плёночная тональная кривая), и уже на нормальной картинке работают автокоррекция, ползунки и любые LUT. Результат помечается как Rec.709, 10 бит. «Всегда» — для файлов без меток (например, после монтажа).")
            }

            Section {
                Toggle(isOn: c.$auto) {
                    Label("Автоматическая цветокоррекция", systemImage: "wand.and.stars")
                }
                if c.auto {
                    DoubleSlider(title: "Сила", value: c.$autoStrength, range: 0...100, neutral: 85) {
                        String(format: "%.0f%%", $0)
                    }
                }
            } header: {
                Text("Авто")
            } footer: {
                Text("Каждое видео анализируется по 8 кадрам: баланс белого по почти серым пикселям, уровни чёрного и белого по перцентилям, экспозиция средних тонов и насыщенность. Поправка одна на весь ролик, поэтому картинка не «мерцает». Ручные ползунки и LUT применяются поверх. У HDR-видео меняются только баланс белого и насыщенность.")
            }

            Section {
                Picker("LUT", selection: c.$lut) {
                    Text("Без LUT").tag("")
                    if !luts.names.isEmpty { Divider() }
                    ForEach(luts.names, id: \.self) { Text($0).tag($0) }
                }
                if !c.lut.isEmpty {
                    DoubleSlider(title: "Интенсивность", value: c.$lutIntensity, range: 0...100, neutral: 100) {
                        String(format: "%.0f%%", $0)
                    }
                }
                if !c.lut.isEmpty {
                    if lutConverts709 {
                        Label("Переводит log в Rec.709 — файл будет помечен как Rec.709", systemImage: "arrow.right.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Toggle("LUT переводит log в Rec.709", isOn: c.$lutTo709)
                            .help("Включите для технических LUT (S-Log3, V-Log, Apple Log … → Rec.709): результат пометится как Rec.709")
                    }
                }
                Picker("Второй LUT", selection: c.$lut2) {
                    Text("Без второго LUT").tag("")
                    if !luts.names.isEmpty { Divider() }
                    ForEach(luts.names, id: \.self) { Text($0).tag($0) }
                }
                .help("Применяется после первого LUT — например, техническое преобразование, затем творческий образ")
                if !c.lut2.isEmpty {
                    DoubleSlider(title: "Интенсивность 2", value: c.$lut2Intensity, range: 0...100, neutral: 100) {
                        String(format: "%.0f%%", $0)
                    }
                }
                HStack {
                    Button { importLUTs() } label: { Label("Добавить…", systemImage: "plus") }
                    Spacer()
                    Button { luts.restoreBuiltins() } label: { Image(systemName: "sparkles") }
                        .help("Восстановить встроенные LUT")
                    Button { luts.revealFolder() } label: { Image(systemName: "folder") }
                        .help("Открыть папку с LUT")
                    Button {
                        let name = c.lut
                        c.lut = ""
                        if c.lut2 == name { c.lut2 = "" }
                        luts.remove(name)
                    } label: { Image(systemName: "trash") }
                        .help("Удалить выбранный LUT (в Корзину)")
                        .disabled(c.lut.isEmpty)
                }
                .buttonStyle(.bordered)
                if let msg = luts.message {
                    Text(msg).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } header: {
                Text("LUT")
            } footer: {
                Text("3D и 1D .cube (Adobe / DaVinci Resolve). Можно перетащить файлы прямо в окно. LUT применяются после коррекции: сначала первый, потом второй (у каждого своя интенсивность).")
            }

            Section {
                Toggle("Сохранять вариант рядом", isOn: c.$saveVariant)
            } header: {
                Text("Результат с коррекцией")
            } footer: {
                Text(c.saveVariant
                     ? "Оригинал не заменяется: рядом появится «имя 1», при следующей обработке — «имя 2», «имя 3» и т. д."
                     : "Применяется настройка «Результат» из раздела «Кодирование».")
            }

            Section("Свет") {
                DoubleSlider(title: "Экспозиция", value: c.$exposure, range: -2...2, step: 0.05) {
                    String(format: "%+.2f EV", $0)
                }
                DoubleSlider(title: "Контраст", value: c.$contrast, range: -100...100)
                DoubleSlider(title: "Света", value: c.$highlights, range: 0...100) { String(format: "−%.0f", $0) }
                DoubleSlider(title: "Тени", value: c.$shadows, range: -100...100)
            }
            Section("Цвет") {
                DoubleSlider(title: "Температура", value: c.$temperature, range: -100...100,
                             track: [.blue, .gray.opacity(0.4), .orange])
                DoubleSlider(title: "Оттенок", value: c.$tint, range: -100...100,
                             track: [.green, .gray.opacity(0.4), .pink])
                DoubleSlider(title: "Насыщенность", value: c.$saturation, range: -100...100)
                DoubleSlider(title: "Красочность", value: c.$vibrance, range: -100...100)
            }
        }
        .formStyle(.grouped)
    }

    private func importLUTs() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if let cube = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cube] }
        panel.message = "Выберите LUT-файлы (.cube)"
        guard panel.runModal() == .OK else { return }
        if let first = luts.importFiles(panel.urls).first { c.lut = first }
    }
}

// MARK: - Controls

private struct IntSlider: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Double = 1
    var unit = ""

    var body: some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: step)
            Text(unit.isEmpty ? "\(value)" : "\(value) \(unit)")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 44, alignment: .trailing)
        }
    }
}

private struct DoubleSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var neutral: Double = 0
    var track: [Color]? = nil
    var format: (Double) -> String = { String(format: "%+.0f", $0) }

    init(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double = 1,
         neutral: Double = 0, track: [Color]? = nil,
         format: @escaping (Double) -> String = { String(format: "%+.0f", $0) }) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.neutral = neutral
        self.track = track
        self.format = format
    }

    private var changed: Bool { abs(value - neutral) > 0.0001 }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundStyle(changed ? Color.accentColor : Color.primary)
                Spacer()
                if changed {
                    Button { value = neutral } label: { Image(systemName: "arrow.uturn.backward.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Сбросить")
                }
                Text(!changed && neutral == 0 ? "0" : format(value))
                    .monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 56, alignment: .trailing)
            }
            Slider(value: $value, in: range, step: step)
                .background(alignment: .center) {
                    if let track {
                        Capsule()
                            .fill(LinearGradient(colors: track, startPoint: .leading, endPoint: .trailing))
                            .frame(height: 3)
                            .padding(.horizontal, 2)
                            .opacity(0.7)
                            .allowsHitTesting(false)
                    }
                }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { value = neutral }
    }
}

// MARK: - Preview

/// One frame of a chosen video with the current colour settings, with a before / after split view.
struct PreviewPane: View {
    enum Mode: Hashable { case after, before, split }

    let settings: ColorSettings
    var queue: [URL] = []

    @State private var videoURL: URL?
    @State private var position = 0.5
    @State private var duration = 0.0
    @State private var source: PreviewSource?
    @State private var frame: CGImage?      // "before", always from the same frame as `rendered`
    @State private var frameID = 0
    @State private var rendered: CGImage?   // "after" (nil when there is nothing to apply)
    @State private var mode: Mode = .after
    @State private var split = 0.5
    @State private var error: String?
    @State private var dropTargeted = false
    @State private var autoGrade: AutoGrade?
    @State private var analyzing = false

    private struct RenderKey: Equatable { let settings: ColorSettings, frameID: Int, auto: AutoGrade? }
    private struct AutoKey: Equatable { let url: URL?, enabled: Bool, lut: String, to709: Bool, logMode: Int }
    private struct FrameKey: Equatable { let url: URL?, position: Double, logMode: Int }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            canvas
            if videoURL != nil {
                Divider()
                bottomBar
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: FrameKey(url: videoURL, position: position, logMode: settings.logMode)) { await loadFrame() }
        .task(id: AutoKey(url: videoURL, enabled: settings.autoEnabled,
                          lut: settings.hasLUT ? settings.lutName : "", to709: settings.lutTo709,
                          logMode: settings.logMode)) { await analyze() }
        .task(id: RenderKey(settings: settings, frameID: frameID, auto: autoGrade)) { await render() }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Выбрать файл…") { chooseVideo() }
                if !queue.isEmpty {
                    Divider()
                    ForEach(Array(Set(queue)).sorted { $0.lastPathComponent < $1.lastPathComponent }, id: \.self) { u in
                        Button(u.lastPathComponent) { videoURL = u }
                    }
                }
            } label: {
                Label(videoURL?.lastPathComponent ?? "Видео для предпросмотра", systemImage: "play.rectangle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            if source?.isLog == true {
                Label("Apple Log → Rec.709", systemImage: "camera.aperture")
                    .font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
            if analyzing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Анализ…").font(.caption).foregroundStyle(.secondary)
                }
            } else if settings.autoEnabled, let autoGrade {
                Label(autoGrade.summary, systemImage: "wand.and.stars")
                    .font(.caption).lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .help("Что сделала автокоррекция для этого видео: \(autoGrade.summary)")
            }
            Picker("", selection: $mode) {
                Text("После").tag(Mode.after)
                Text("До").tag(Mode.before)
                Image(systemName: "rectangle.split.2x1").tag(Mode.split)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(frame == nil)
            .help("После / до / сравнение шторкой")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "timeline.selection").foregroundStyle(.secondary)
            Slider(value: $position, in: 0...1)
            Text(timecode(position * duration)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private var canvas: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let frame {
                    let size = fit(frame, in: CGSize(width: geo.size.width - 24, height: geo.size.height - 24))
                    image(for: frame, size: size)
                        .frame(width: size.width, height: size.height)
                        .shadow(color: .black.opacity(0.5), radius: 12)
                } else {
                    placeholder
                }
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(8)
                }
                if let error, frame != nil {
                    VStack {
                        Spacer()
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.red.opacity(0.8), in: Capsule())
                            .padding(12)
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: { Compressor.isVideo($0) }) else { return false }
            videoURL = u
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40, weight: .light))
            Text(error ?? "Перетащите сюда видео или выберите его сверху,\nчтобы увидеть цветокоррекцию")
                .multilineTextAlignment(.center)
            Button("Выбрать видео…") { chooseVideo() }.buttonStyle(.bordered)
        }
        .foregroundStyle(.white.opacity(0.7))
    }

    @ViewBuilder private func image(for frame: CGImage, size: CGSize) -> some View {
        let after = rendered ?? frame
        switch mode {
        case .after: Image(decorative: after, scale: 1).resizable()
        case .before: Image(decorative: frame, scale: 1).resizable().overlay(alignment: .topLeading) { tag("До") }
        case .split:
            ZStack(alignment: .leading) {
                Image(decorative: after, scale: 1).resizable()
                Image(decorative: frame, scale: 1).resizable()
                    .mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
                Rectangle().fill(.white).frame(width: 2).offset(x: size.width * split - 1)
                    .shadow(radius: 2)
                Circle().fill(.white).frame(width: 22, height: 22)
                    .overlay(Image(systemName: "arrow.left.and.right").font(.caption2.bold()).foregroundStyle(.black))
                    .offset(x: size.width * split - 11)
            }
            .overlay(alignment: .topLeading) { tag("До") }
            .overlay(alignment: .topTrailing) { tag("После") }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                split = min(max(g.location.x / max(size.width, 1), 0), 1)
            })
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(8)
    }

    private func fit(_ img: CGImage, in box: CGSize) -> CGSize {
        let a = CGFloat(img.width) / max(CGFloat(img.height), 1)
        let w = max(box.width, 1), h = max(box.height, 1)
        return w / h > a ? CGSize(width: h * a, height: h) : CGSize(width: w, height: w / a)
    }

    private func timecode(_ t: Double) -> String {
        let s = Int(t.isFinite ? t : 0)
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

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
        let pos = position, mode = settings.logMode
        do {
            let src = try await Task.detached(priority: .userInitiated) {
                try await PreviewSource.decode(url, at: pos, logMode: mode)
            }.value
            if Task.isCancelled { return }
            duration = src.duration
            source = src
            frameID += 1
            error = nil
        } catch {
            if Task.isCancelled { return }
            source = nil; frame = nil; rendered = nil
            self.error = "Не удалось получить кадр: \(error.localizedDescription)"
        }
    }

    /// Automatic correction for the preview video (the export analyses every file the same way).
    private func analyze() async {
        guard settings.autoEnabled, let url = videoURL else { autoGrade = nil; analyzing = false; return }
        analyzing = true
        let s = settings
        let result = await Task.detached(priority: .userInitiated) { () -> AutoGrade? in
            guard let base = try? ColorGrader(s) else { return nil }
            return try? await AutoGrade.analyze(url, logMode: s.logMode) { base.analysisInput($0, space: $1, hdr: $2) }
        }.value
        if Task.isCancelled { return }
        autoGrade = result
        analyzing = false
    }

    /// Before and after are produced together from the same decoded frame and shown at once.
    private func render() async {
        guard let src = source else { return }
        let auto = autoGrade
        let s = settings
        let result = await Task.detached(priority: .userInitiated) {
            Result { try src.render(s, auto: auto) }
        }.value
        if Task.isCancelled { return }
        switch result {
        case let .success(pair):
            frame = pair.before; rendered = pair.after; error = nil
        case let .failure(e):
            if let before = try? src.render(ColorSettings()).before { frame = before }
            rendered = nil; error = e.localizedDescription
        }
    }
}

func formatBytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
