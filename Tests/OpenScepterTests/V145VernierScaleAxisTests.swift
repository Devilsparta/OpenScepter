import AppKit
import SwiftUI
import Testing
import OpenScepterCore
@testable import OpenScepter

extension AppKitIntegrationTests {
    @Suite("v1.4.5 vernier scale")
    struct V145VernierScaleAxisTests {}
}

extension AppKitIntegrationTests.V145VernierScaleAxisTests {
    @Test func fixedGraduationsMapToRealItems() {
        for count in 2...18 {
            let layout = VernierScaleLayout(count: count)
            let marks = layout.ticks.filter { $0.kind == .major }
            #expect(marks.count == count)
            for (i, tick) in marks.enumerated() {
                let expected = 0.11 + 0.78 * Double(i) / Double(count - 1)
                #expect(abs(tick.t - expected) < 1e-9)
                #expect(abs(layout.position(for: Double(i)) - expected) < 1e-9)
            }
            let minorCount = count <= 6 ? 3 : (count <= 12 ? 1 : 0)
            #expect(layout.ticks.count == count + (count - 1) * minorCount)
            #expect(layout.ticks.filter { $0.kind == .half }.count == (count <= 12 ? count - 1 : 0))
        }
    }

    @Test func denseScaleKeepsContinuousMapping() {
        let layout = VernierScaleLayout(count: 101)
        #expect(layout.intervals == 16)
        #expect(layout.ticks == VernierScaleLayout(count: 19).ticks)
        #expect(layout.ticks.filter { $0.kind == .major }.count == 17)
        #expect(layout.ticks.filter { $0.kind == .fine }.count == 32)
        #expect(abs(layout.position(for: 50.5) - 0.5039) < 1e-9)
        #expect(layout.position(for: 101) == VernierScaleLayout.tMax)
    }

    @Test func emptyAndSingleItemScalesAreSymmetric() {
        for count in 0...1 {
            let layout = VernierScaleLayout(count: count)
            #expect(layout.position(for: 0) == 0.5)
            #expect(layout.ticks.filter { $0.kind == .major }.map(\.t) == [0.5])
            for (a, b) in zip(layout.ticks, layout.ticks.reversed()) {
                #expect(abs(a.t + b.t - 1) < 1e-9)
            }
        }
    }

    @Test func previewOverridesFractionalWheelPositionAndBounceIsBounded() {
        let layout = VernierScaleLayout(count: 5)
        let wheel = 0.45
        func cursor(_ index: Int?) -> Double {
            let offset = layout.previewOffset(scrollPosition: wheel, hoveredIndex: index)
            return layout.cursorPosition(index: wheel + offset, boundaryBump: 0, height: 612)
        }
        #expect(cursor(2) == 0.5)
        #expect(cursor(4) == VernierScaleLayout.tMax)
        #expect(cursor(nil) == layout.position(for: wheel))
        #expect(cursor(5) == cursor(nil))
        #expect(layout.cursorPosition(index: 0, boundaryBump: 8, height: 612) < VernierScaleLayout.tMin)
        #expect(layout.cursorPosition(index: 4, boundaryBump: -8, height: 612) > VernierScaleLayout.tMax)
        #expect(layout.cursorPosition(index: 0, boundaryBump: 100, height: 612) == 0.06)
        #expect(layout.cursorPosition(index: 4, boundaryBump: -100, height: 612) == 0.94)
        let tick = layout.ticks[0]
        #expect(tick.illumination(at: tick.t) == 1)
        #expect(abs(tick.illumination(at: tick.t + 0.045) - 0.5) < 1e-9)
        #expect(tick.illumination(at: tick.t + 0.1) == 0)
    }

    @MainActor
    @Test(arguments: [SwitcherExpandSide.right, .left])
    func renderedCursorTravelsWithSelectionAndEdgesStayClear(side: SwitcherExpandSide) async throws {
        _ = NSApplication.shared
        var centers: [Double] = []
        for index in [0, 2, 4] {
            let bitmap = try render(side: side, index: index)
            let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
            try #require(bitmap.hasAlpha && w >= 544 && h >= 612)
            var edgeAlpha: CGFloat = 0
            for x in [0, 1, w - 2, w - 1] {
                for y in 0..<h {
                    edgeAlpha = max(edgeAlpha, bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1)
                }
            }
            for y in [0, 1, h - 2, h - 1] {
                for x in 0..<w {
                    edgeAlpha = max(edgeAlpha, bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1)
                }
            }
            #expect(edgeAlpha < 0.03)
            let center = try orangeCentroid(in: bitmap, side: side)
            #expect(abs(center - (0.11 + 0.78 * Double(index) / 4)) < 0.015)
            centers.append(center)
            await Task.yield()
        }
        #expect(centers[2] - centers[0] > 0.74)
    }

    @MainActor
    private func render(side: SwitcherExpandSide, index: Int) throws -> NSBitmapImageRep {
        let model = SwitcherViewModel()
        model.expandSide = side
        model.windows = (0..<5).map {
            DesktopWindowItem(windowID: CGWindowID($0 + 1), pid: -1, appName: "Test",
                              bundleIdentifier: "test.vernier", windowTitle: "Window \($0 + 1)")
        }
        model.selectedIndex = index
        for _ in 0..<32 { model.stepPhysics(dt: 0.04) }
        try #require(model.scrollPosition == Double(index))
        let host = NSHostingView(rootView: ArcWheelCarouselView(viewModel: model).preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func orangeCentroid(in bitmap: NSBitmapImageRep, side: SwitcherExpandSide) throws -> Double {
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        var pixels = 0, weightedY = 0
        for y in 0..<h {
            var orange = 0
            for inset in 0..<(60 * w / 544) {
                let x = side == .right ? inset : w - 1 - inset
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.alphaComponent > 0.65, c.redComponent > 0.75,
                      c.greenComponent < 0.65, c.blueComponent < 0.4 else { continue }
                orange += 1
            }
            // Isolate the pointer and capsule from the thin amber progress line.
            if orange >= 6 * w / 544 {
                pixels += orange
                weightedY += y * orange
            }
        }
        try #require(pixels > 40)
        return Double(weightedY) / Double(pixels) / Double(h)
    }
}
