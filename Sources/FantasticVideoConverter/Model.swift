import Foundation
import SwiftUI

struct Item: Identifiable {
    enum Status {
        case waiting, working
        case done(before: Int, after: Int, saved: URL?)
        case skipped(String)
        case failed(String)
    }
    let id = UUID()
    let url: URL
    var status: Status = .waiting
    var progress: Double? = nil
}

@MainActor
final class Processor: ObservableObject {
    static let shared = Processor()
    @Published var items: [Item] = []
    @Published var savedBytes = 0
    private var running = false
    private var queue: [Item] = []

    var busy: Bool {
        items.contains { if case .waiting = $0.status { return true }; if case .working = $0.status { return true }; return false }
    }

    func add(_ urls: [URL]) {
        // .cube files go to the LUT library, everything else is treated as video.
        let luts = urls.filter(LUTFiles.isLUT)
        if !luts.isEmpty {
            let added = LUTStore.shared.importFiles(luts)
            // A single dropped LUT is selected right away.
            if added.count == 1 { UserDefaults.standard.set(added[0], forKey: Prefs.cLUTKey) }
        }
        let urls = urls.filter { !LUTFiles.isLUT($0) }
        guard !urls.isEmpty else { return }
        Task {
            let files = await Task.detached { Compressor.collect(urls) }.value
            guard !files.isEmpty else { return }
            let new = files.map { Item(url: $0) }
            items.insert(contentsOf: new, at: 0)
            queue.append(contentsOf: new)
            await drain()
        }
    }

    /// Videos are encoded one at a time: the hardware encoder is already saturated by a single stream.
    private func drain() async {
        guard !running else { return }
        running = true
        while !queue.isEmpty {
            await handle(queue.removeFirst())
        }
        running = false
    }

    private func handle(_ item: Item) async {
        set(item.id, .working)
        do {
            let id = item.id
            let outcome = try await Compressor.process(item.url) { p in
                Task { @MainActor in Processor.shared.setProgress(id, p) }
            }
            switch outcome {
            case let .compressed(b, a, saved):
                if saved == nil { savedBytes += b - a }
                set(item.id, .done(before: b, after: a, saved: saved))
            case let .skipped(why):
                set(item.id, .skipped(why))
            }
        } catch {
            set(item.id, .failed(error.localizedDescription))
        }
    }

    private func set(_ id: UUID, _ s: Item.Status) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].status = s
            if case .working = s {} else { items[i].progress = nil }
        }
    }

    func setProgress(_ id: UUID, _ p: Double) {
        if let i = items.firstIndex(where: { $0.id == id }), case .working = items[i].status {
            items[i].progress = p
        }
    }

    func clear() { items.removeAll { if case .working = $0.status { return false }; if case .waiting = $0.status { return false }; return true } }
}
