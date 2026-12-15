import SwiftUI
import AVKit
import UniformTypeIdentifiers

struct PreviewView: View {
    @StateObject private var m = PreviewModel.shared
    @State private var pickLUT = false
    @State private var pickVideo = false

    var body: some View {
        HSplitView {
            ZStack(alignment: .topLeading) {
                if m.url != nil {
                    VideoPlayer(player: m.player)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "play.rectangle").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text("Перетащите видео сюда или нажмите «Открыть видео…»").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if m.showOriginal && m.url != nil {
                    Text("ОРИГИНАЛ").font(.caption.bold()).padding(6)
                        .background(.black.opacity(0.6)).foregroundStyle(.white).cornerRadius(6).padding(10)
                }
            }
            .frame(minWidth: 460, minHeight: 320)
            .background(Color.black.opacity(0.9))

            controls.frame(minWidth: 280, idealWidth: 300, maxWidth: 360)
        }
        .dropDestination(for: URL.self) { urls, _ in
            if let v = urls.first(where: { Compressor.isVideo($0) }) { m.load(v); return true }
            return false
        }
        .fileImporter(isPresented: $pickVideo, allowedContentTypes: [.movie, .mpeg4Movie, .quickTimeMovie]) { r in
            if case let .success(u) = r { m.load(u) }
        }
        .fileImporter(isPresented: $pickLUT, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .text, .data]) { r in
            if case let .success(u) = r { m.importLUT(u) }
        }
        .alert("Не удалось загрузить LUT", isPresented: Binding(get: { m.errorText != nil }, set: { if !$0 { m.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(m.errorText ?? "") }
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Открыть видео…") { pickVideo = true }
                    Toggle("Оригинал", isOn: $m.showOriginal).toggleStyle(.button)
                        .help("Показать видео без цветокоррекции для сравнения")
                        .disabled(m.url == nil)
                }

                GroupBox("LUT") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(m.grade.lutName ?? "не выбран").lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(m.grade.lutName == nil ? .secondary : .primary)
                            Spacer()
                            if m.grade.lutPath != nil { Button("Убрать") { m.removeLUT() } }
                            Button("Выбрать .cube…") { pickLUT = true }
                        }
                        row("Сила LUT", $m.grade.lutIntensity, 0...1, format: "%.0f%%", scale: 100)
                            .disabled(m.grade.lutPath == nil)
                    }
                }

                GroupBox("До LUT (для Log-съёмки)") {
                    VStack(spacing: 4) {
                        row("Экспозиция, EV", $m.grade.exposure, -3...3, format: "%.2f")
                        row("Температура, K", $m.grade.temperature, 2500...12000, format: "%.0f")
                        row("Оттенок", $m.grade.tint, -100...100, format: "%.0f")
                    }
                }

                GroupBox("После LUT") {
                    VStack(spacing: 4) {
                        row("Контраст", $m.grade.contrast, 0.5...1.5, format: "%.2f")
                        row("Насыщенность", $m.grade.saturation, 0...2, format: "%.2f")
                    }
                }

                Toggle("Применять к сжатию видео", isOn: $m.grade.applyToExport)
                Text("С включённой коррекцией видео кодируется в SDR Rec.709 (8 бит), разрешение и звук как в настройках.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Сбросить цвет") { m.reset() }.disabled(m.grade.isIdentity)
            }
            .padding(12)
        }
    }

    private func row(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>,
                     format: String, scale: Double = 1) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading).font(.callout)
            Slider(value: v, in: r)
            Text(String(format: format, v.wrappedValue * scale)).monospacedDigit().font(.callout)
                .frame(width: 48, alignment: .trailing)
        }
    }
}
