import AppKit
import SwiftUI
import Testing
import OpenScepterCore
@testable import OpenScepter

extension AppKitIntegrationTests {
    @Suite("v1.4.3 switcher glow bleed")
    @MainActor
    struct V143SwitcherGlowBleedTests {}
}

extension AppKitIntegrationTests.V143SwitcherGlowBleedTests {
    @Test(arguments: [SwitcherExpandSide.right, .left], [0.0, 0.45])
    func panelEdgesAreTransparent(side: SwitcherExpandSide, position: Double) throws {
        _ = NSApplication.shared
        let model = SwitcherViewModel()
        model.expandSide = side
        model.windows = (0..<5).map {
            DesktopWindowItem(windowID: CGWindowID($0 + 1), pid: -1, appName: "OpenScepter",
                              bundleIdentifier: "test.switcher", windowTitle: "Window \($0 + 1)")
        }
        if position > 0 {
            // Advance the real exponential spring once, without starting the animation timer.
            model.selectedIndex = 1
            model.stepPhysics(dt: -log(1 - position) / 20)
        }
        #expect(abs(model.scrollPosition - position) < 0.000001)
        let host = NSHostingView(rootView: ArcWheelCarouselView(viewModel: model).preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap: NSBitmapImageRep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let w = bitmap.pixelsWide
        let h = bitmap.pixelsHigh
        try #require(host.bounds.size == CGSize(width: 544, height: 612))
        try #require(bitmap.hasAlpha && w >= 544 && h >= 612)
        func alpha(_ x: Int, _ y: Int) -> CGFloat {
            bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1
        }
        let vertical = [0, 1, w - 2, w - 1].map { x in
            (0..<h).map { y in alpha(x, y) }.max()!
        }
        let horizontal = [0, 1, h - 2, h - 1].map { y in
            (0..<w).map { x in alpha(x, y) }.max()!
        }
        #expect(alpha(w / 2, h / 2) > 0.4)
        #expect(vertical.max()! < 0.03)
        #expect(horizontal.max()! < 0.03)

        // A clipped filter texture can leave perfectly transparent panel edges.
        // Check that the glow survives *outside* the card, then gradually fades.
        let y = h / 2 - (position == 0 ? 0 : 34 * h / 612)
        let falloff = (0...(80 * w / 544)).map { inset in
            alpha(side == .right ? w - 1 - inset : inset, y)
        }
        #expect(falloff.last! > 0.03)
        #expect(falloff.last! < 0.5)
        let largestStep = zip(falloff, falloff.dropFirst()).map { abs($0 - $1) }.max()!
        #expect(largestStep < 0.03)
    }

    @Test func placementPreservesRailDistanceAndFlipThreshold() {
        let screen = CGRect(x: -1600, y: 100, width: 1600, height: 900)
        let visible = screen.insetBy(dx: 80, dy: 30)
        let threshold = visible.maxX - (468 + 14 + 10)
        for x in [threshold, threshold + 1] {
            let mouse = CGPoint(x: x, y: visible.midY)
            let (frame, side) = SwitcherLayout.placement(mouse: mouse, visibleFrame: visible, screenFrame: screen)
            #expect(side == (x == threshold ? .right : .left))
            #expect(frame.size == CGSize(width: 544, height: 612))
            #expect(frame.midY == mouse.y)
            let apex = side == .right ? frame.minX + 45 : frame.maxX - 45
            #expect(abs(apex - x) == 51)
            #expect(abs(apex - frame.midX) - SwitcherLayout.cardWidth / 2 == 48)
        }
    }

    @Test func screenEdgesAllowOnlyTransparentBleedUnderTheDock() {
        let screen = CGRect(x: 0, y: 0, width: 1024, height: 768)
        for inset in [0, 40, 90] {
            let visible = screen.insetBy(dx: CGFloat(inset), dy: 25)
            for x in stride(from: visible.minX, through: visible.maxX, by: 1) {
                let mouse = CGPoint(x: x, y: x < visible.midX ? visible.minY : visible.maxY)
                let (frame, side) = SwitcherLayout.placement(mouse: mouse, visibleFrame: visible, screenFrame: screen)
                let start = frame.midX - SwitcherLayout.cardWidth / 2
                let end = frame.midX + SwitcherLayout.cardWidth / 2
                let extra = SwitcherLayout.cardWidth * 0.022
                #expect(screen.contains(frame))
                #expect(frame.minX >= visible.minX - 64)
                #expect(frame.maxX <= visible.maxX + 64)
                #expect(start - (side == .left ? extra : 0) >= visible.minX + 18)
                #expect(end + (side == .right ? extra : 0) <= visible.maxX - 18)
            }
        }
    }
}
