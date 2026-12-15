import SwiftUI

struct ContentView: View {
    @StateObject private var proc = Processor.shared
    @StateObject private var preview = PreviewModel.shared
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.vUseQualityKey) private var vUseQ = true
    @AppStorage(Prefs.vQualityKey) private var vQ = 65
    @AppStorage(Prefs.vBitrateKey) private var vBitrate = 5000
    @AppStorage(Prefs.vMaxHeightKey) private var vMaxH = 0
    @AppStorage(Prefs.aAACKey) private var aAAC = true
    @AppStorage(Prefs.aKbpsKey) private var aKbps = 160
    @AppStorage(Prefs.vMetaKey) private var vMeta = true

    @State private var targeted = false
    @State private var showSettings = true

    var body: some View {
        VStack(spacing: 12) {
            dropZone
            HStack {
                Button { openWindow(id: "preview") } label: {
                    Label("Предпросмотр и цвет (LUT)…", systemImage: "slider.horizontal.below.rectangle")
                }
                if preview.grade.applyToExport && !preview.grade.isIdentity {
                    Label("Коррекция применится к сжатию", systemImage: "paintpalette").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            DisclosureGroup("Настройки", isExpanded: $showSettings) { settings.padding(.top, 6) }
            if !proc.items.isEmpty { results }
        }
        .padding(16)
        .dropDestination(for: URL.self) { urls, _ in
            proc.add(urls); return true
        } isTargeted: { targeted = $0 }
    }

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8]))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
                .background(targeted ? Color.accentColor.opacity(0.08) : .clear)
            VStack(spacing: 6) {
                Image(systemName: "film.stack").font(.system(size: 36))
                Text("Перетащите видео или папки сюда").font(.headline)
                Text("MP4 · MOV · M4V → H.265 (HEVC), аппаратно на Apple Silicon. Оригинал уйдёт в Корзину")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding()
        }
        .frame(height: 140)
    }

    private var settings: some View {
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
    }

    private func slider(_ title: String, _ v: Binding<Int>, _ r: ClosedRange<Int>,
                        step: Double = 1, valueWidth: CGFloat = 32) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0) }),
                   in: Double(r.lowerBound)...Double(r.upperBound), step: step)
            Text("\(v.wrappedValue)").monospacedDigit().frame(width: valueWidth, alignment: .trailing)
        }
    }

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
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    preview.load(item.url)
                    openWindow(id: "preview")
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
        case let .done(b, a):
            Text("\(fmt(b)) → \(fmt(a))  −\(100 - a * 100 / max(b, 1))%").foregroundStyle(.green)
        case let .skipped(w): Text(w).foregroundStyle(.secondary)
        case let .failed(m): Text(m).foregroundStyle(.red).lineLimit(1).help(m)
        }
    }

    private func fmt(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
}
