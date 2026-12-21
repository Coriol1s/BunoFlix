import CoreGraphics
import Foundation
import ImageIO
import NavigatorKit

// parity: player.scrub-trickplay
@MainActor
final class TrickplayPreviewLoader {
    let variant: TrickplaySource.Variant
    private let source: TrickplaySource
    private let show: (CGImage, Double) -> Void
    private let fail: () -> Void
    private var target: TrickplaySource.Cell?
    private var loads: [Int: Task<Void, Never>] = [:]
    private var sheets: [Int: CGImage] = [:]
    private var recency: [Int] = []

    init(source: TrickplaySource, variant: TrickplaySource.Variant,
         show: @escaping (CGImage, Double) -> Void, fail: @escaping () -> Void) {
        self.source = source
        self.variant = variant
        self.show = show
        self.fail = fail
    }

    func request(at time: Double) {
        let cell = variant.cell(at: time)
        guard target != cell else { return }
        let enteredSheet = target?.sheet != cell.sheet
        target = cell
        let nextSheet = cell.sheet < variant.lastSheet ? cell.sheet + 1 : nil
        // keep at most two downloads while the finger crosses sheets.
        for index in loads.keys where index != cell.sheet && index != nextSheet {
            loads.removeValue(forKey: index)?.cancel()
        }
        if let sheet = sheets[cell.sheet] {
            showCell(cell, in: sheet)
        } else {
            load(cell.sheet)
        }
        if enteredSheet, target != nil, let nextSheet { load(nextSheet) }
    }

    func end() {
        target = nil
    }

    func close() {
        end()
        for task in loads.values { task.cancel() }
        loads.removeAll()
        sheets.removeAll()
        recency.removeAll()
    }

    private func load(_ index: Int) {
        guard sheets[index] == nil, loads[index] == nil else { return }
        guard let request = source.request(for: variant, sheet: index) else {
            fail()
            return
        }
        loads[index] = Task { [weak self] in
            let sheet = await Self.decodeSheet(request)
            guard !Task.isCancelled, let self else { return }
            self.loads[index] = nil
            guard let sheet else {
                self.fail()
                return
            }
            self.sheets[index] = sheet
            self.touch(index)
            if self.recency.count > 3 { self.sheets[self.recency.removeFirst()] = nil }
            if let target = self.target, target.sheet == index { self.showCell(target, in: sheet) }
        }
    }

    private func showCell(_ cell: TrickplaySource.Cell, in sheet: CGImage) {
        guard let image = sheet.cropping(to: cell.rect),
              image.width == variant.width, image.height == variant.height else {
            fail()
            return
        }
        touch(cell.sheet)
        show(image, cell.startSeconds)
    }

    private func touch(_ index: Int) {
        recency.removeAll { $0 == index }
        recency.append(index)
    }

    @concurrent
    private nonisolated static func decodeSheet(_ request: URLRequest) async -> CGImage? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        // decode here so cropping a cached sheet does not decode on the main actor.
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }
}
