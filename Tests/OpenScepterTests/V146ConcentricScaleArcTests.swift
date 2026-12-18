import AppKit
import SwiftUI
import Testing
import OpenScepterCore
@testable import OpenScepter

extension AppKitIntegrationTests {
    @Suite("v1.4.6 concentric switcher scale")
    struct V146ConcentricScaleArcTests {}
}

extension AppKitIntegrationTests.V146ConcentricScaleArcTests {
    private func drum(_ position: Double, count: Int = 9, entrance: Double = 1, bump: Double = 0) -> ConcentricDrumLayout {
        ConcentricDrumLayout(count: count, scrollPosition: position, entrance: entrance, boundaryBump: bump)
    }

    @Test func onlyLocalRealQuarterStepsAreDrawn() {
        #expect(drum(0, count: 0).visibleQuarters.isEmpty)
        #expect(drum(0, count: 0).readout == "–")
        #expect(drum(0, count: 1).visibleQuarters == 0..<1)
        #expect(drum(0, count: 2).visibleQuarters == 0..<5)
        #expect(drum(0).visibleQuarters == 0..<17)
        #expect(drum(8).visibleQuarters == 16..<33)
        let large = drum(10_000, count: 20_000)
        #expect(large.visibleQuarters == 39_984..<40_017)
        #expect(large.readout == "10001")
        let marks = (40_000...40_004).map { large.tick(at: $0, hoveredIndex: nil) }
        #expect(marks[0].y == 0)
        #expect(marks[1].length < marks[2].length)
        #expect(marks[2].length > marks[3].length)
        #expect(marks[4].length > marks[2].length)
    }

    @Test func ringsSharePhaseEntranceAndBoundaryDisplacement() {
        for entrance in [0.0, 0.5, 1] {
            for bump in [-12.0, 0, 12] {
                var previous = Double.infinity
                for position in [3.0, 3.45, 4, 4.55, 5] {
                    let layout = drum(position, entrance: entrance, bump: bump)
                    let inner = layout.tick(at: 16, hoveredIndex: nil).y
                    let outer = layout.offset(at: 4, radius: ConcentricDrumLayout.cardRadius)
                    let phase = sin((4 - position) * 0.30) * (0.28 + 0.72 * entrance)
                    #expect(abs(inner - (120 * phase + bump)) < 1e-8)
                    #expect(abs(outer - (214 * phase + bump)) < 1e-8)
                    #expect(inner < previous)
                    previous = inner
                }
            }
        }
        #expect(drum(0).visibleQuarters.allSatisfy { drum(0).tick(at: $0, hoveredIndex: nil).y >= 0 })
        #expect(drum(8).visibleQuarters.allSatisfy { drum(8).tick(at: $0, hoveredIndex: nil).y <= 0 })
    }

    @Test func localFadeIsSymmetricAndVanishesAtHorizon() {
        let layout = drum(5, count: 11)
        #expect(layout.visibility(at: 5) == 1)
        for distance in [0.25, 1, 2, 3, 4, 4.2, 5] {
            #expect(abs(layout.visibility(at: 5 + distance) - layout.visibility(at: 5 - distance)) < 1e-9)
            if distance >= 4.2 {
                #expect(layout.visibility(at: 5 + distance) == 0)
            } else {
                #expect(layout.visibility(at: 5 + distance) < layout.visibility(at: 5 + distance - 0.25))
            }
        }
        #expect(layout.visibility(at: 9) < 0.01)
    }

    @Test func hoverLightsOnlyOneMajorTick() {
        let layout = drum(4)
        for quarter in layout.visibleQuarters {
            let normal = layout.tick(at: quarter, hoveredIndex: nil)
            let hovered = layout.tick(at: quarter, hoveredIndex: 3)
            if quarter == 12 {
                #expect(hovered.y == normal.y)
                #expect(hovered.light > normal.light)
                #expect(hovered.length > normal.length)
                #expect(hovered.opacity > normal.opacity)
            } else {
                #expect(hovered == normal)
            }
        }
        #expect(layout.readout == "05")
    }

    @MainActor
    @Test(arguments: [SwitcherExpandSide.right, .left])
    func renderedPointerStaysCenteredWhileTicksChangeSides(side: SwitcherExpandSide) async throws {
        _ = NSApplication.shared
        for position in [0.0, 0.45, 4, 4.45, 8] {
            let bitmap = try render(side: side, position: position)
            let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
            try #require(bitmap.hasAlpha && w >= 544 && h >= 612)
            let sx = CGFloat(w) / 544, sy = CGFloat(h) / 612
            func alpha(_ x: Int, _ y: Int) -> CGFloat {
                bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1
            }
            var edgeAlpha: CGFloat = 0
            for x in [0, 1, w - 2, w - 1] {
                for y in 0..<h { edgeAlpha = max(edgeAlpha, alpha(x, y)) }
            }
            for y in [0, 1, h - 2, h - 1] {
                for x in 0..<w { edgeAlpha = max(edgeAlpha, alpha(x, y)) }
            }
            #expect(edgeAlpha == 0)

            // Measure the solid arrow and pill border separately, excluding the moving tick tips.
            for band in [5..<33, 34..<44] {
                var pixels = 0
                var sumY: CGFloat = 0
                for inset in Int(CGFloat(band.lowerBound) * sx)..<Int(CGFloat(band.upperBound) * sx) {
                    let x = side == .right ? inset : w - 1 - inset
                    for y in 0..<h {
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              c.alphaComponent > 0.72, c.redComponent > 0.80,
                              c.greenComponent < 0.63, c.blueComponent < 0.36 else { continue }
                        pixels += 1
                        sumY += CGFloat(y) + 0.5
                    }
                }
                try #require(pixels > 15)
                let centerY = sumY / CGFloat(pixels) / sy
                #expect(abs(centerY - 306) < 1.5)
            }

            // Sample outside the fixed halo, between the local arc and the card stack.
            func peak(_ rows: Range<Int>) -> CGFloat {
                var value: CGFloat = 0
                for inset in Int(30 * sx)..<Int(57 * sx) {
                    let x = side == .right ? inset : w - 1 - inset
                    for y in Int(CGFloat(rows.lowerBound) * sy)..<Int(CGFloat(rows.upperBound) * sy) {
                        value = max(value, alpha(x, y))
                    }
                }
                return value
            }
            if position == 0 || position == 4 || position == 8 {
                let above = peak(213..<280), below = peak(332..<399)
                #expect(position == 0 ? above < 0.15 : above > 0.45)
                #expect(position == 8 ? below < 0.15 : below > 0.45)
            }
            #expect(peak(0..<165) < 0.03)
            #expect(peak(447..<612) < 0.03)
            await Task.yield()
        }
    }

    @MainActor
    private func render(side: SwitcherExpandSide, position: Double) throws -> NSBitmapImageRep {
        let model = SwitcherViewModel()
        model.expandSide = side
        model.windows = (0..<9).map {
            DesktopWindowItem(windowID: CGWindowID($0 + 1), pid: -1, appName: "Test",
                              bundleIdentifier: "test.drum", windowTitle: "Window \($0 + 1)")
        }
        model.selectedIndex = Int(position)
        for _ in 0..<32 { model.stepPhysics(dt: 0.04) }
        let fraction = position - floor(position)
        if fraction > 0 {
            model.selectedIndex += 1
            model.stepPhysics(dt: -log(1 - fraction) / 20)
        }
        try #require(abs(model.scrollPosition - position) < 1e-9)
        let host = NSHostingView(rootView: ArcWheelCarouselView(viewModel: model).preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }
}
