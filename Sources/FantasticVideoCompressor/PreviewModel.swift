import Foundation
import AVFoundation
import SwiftUI

/// Thread-safe holder read by the Core Image handler on every frame.
final class GradeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _grade = ColorGrade()
    private var _bypass = false

    func set(grade: ColorGrade? = nil, bypass: Bool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let grade { _grade = grade }
        if let bypass { _bypass = bypass }
    }
    func get() -> (ColorGrade, Bool) {
        lock.lock(); defer { lock.unlock() }
        return (_grade, _bypass)
    }
}

@MainActor
final class PreviewModel: ObservableObject {
    static let shared = PreviewModel()

    let player = AVPlayer()
    private let box = GradeBox()

    @Published var url: URL?
    @Published var errorText: String?
    @Published var grade: ColorGrade {
        didSet {
            box.set(grade: grade)
            grade.save()
            refresh()
        }
    }
    @Published var showOriginal = false {
        didSet { box.set(bypass: showOriginal); refresh() }
    }

    init() {
        let g = ColorGrade.load()
        grade = g
        box.set(grade: g)
    }

    func load(_ url: URL) {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let box = self.box
        item.videoComposition = GradeProcessor.makeComposition(asset: asset, target: nil) { box.get() }
        player.replaceCurrentItem(with: item)
        self.url = url
        player.pause()
    }

    func importLUT(_ url: URL) {
        do {
            let (path, name) = try LUTCache.importLUT(url)
            grade.lutPath = path
            grade.lutName = name
        } catch {
            errorText = error.localizedDescription
        }
    }

    func removeLUT() {
        grade.lutPath = nil
        grade.lutName = nil
    }

    func reset() {
        var g = ColorGrade()
        g.applyToExport = grade.applyToExport
        grade = g
    }

    /// While paused, force the current frame to be rendered again with the new settings.
    private func refresh() {
        guard player.currentItem != nil, player.rate == 0 else { return }
        player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
