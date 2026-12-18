import OpenScepterCore
import SwiftUI

/// Positions are fractions of the panel height. Only the graduation density is
/// quantized for long lists, never the cursor or its numeric readout.
struct VernierScaleLayout {
    static let tMin = 0.11
    static let tMax = 0.89
    let count: Int

    var intervals: Int { count > 18 ? 16 : max(0, count - 1) }
    var subdivisions: Int {
        switch count {
        case ...6: return 4
        case ...12: return 2
        case ...18: return 1
        default: return 3
        }
    }

    func position(for index: Double) -> Double {
        guard count > 1 else { return 0.5 }
        return Self.tMin + (Self.tMax - Self.tMin) * min(1, max(0, index / Double(count - 1)))
    }

    func previewOffset(scrollPosition: Double, hoveredIndex: Int?) -> Double {
        guard let hoveredIndex, (0..<count).contains(hoveredIndex) else { return 0 }
        return Double(hoveredIndex) - scrollPosition
    }

    func cursorPosition(index: Double, boundaryBump: Double, height: CGFloat) -> Double {
        // The cards bounce inward. The indicator travels slightly past the stop.
        min(0.94, max(0.06, position(for: index) - boundaryBump / max(1, height)))
    }

    var ticks: [Tick] {
        if intervals == 0 {
            return (-4...4).map { Tick(t: 0.5 + Double($0) * 0.06, kind: $0 == 0 ? .major : .fine) }
        }
        let divisions = intervals * subdivisions
        return (0...divisions).map { i in
            let t = Self.tMin + (Self.tMax - Self.tMin) * Double(i) / Double(divisions)
            let part = i % subdivisions
            let kind: Tick.Kind = part == 0 ? .major : (2 * part == subdivisions ? .half : .fine)
            return Tick(t: t, kind: kind)
        }
    }

    struct Tick: Equatable {
        enum Kind { case major, half, fine }
        let t: Double
        let kind: Kind

        func illumination(at cursor: Double) -> Double {
            let f = max(0, 1 - abs(t - cursor) / 0.09)
            return f * f * (3 - 2 * f)
        }
    }
}

/// Only the hover offset is spring-animated. Wheel position and end-stop
/// displacement come straight from the drum's existing physics updates.
struct VernierScaleAxis: View, Animatable {
    let layout: VernierScaleLayout
    let side: SwitcherExpandSide
    let scrollPosition: Double
    let boundaryBump: Double
    var previewOffset: Double

    var animatableData: Double {
        get { previewOffset }
        set { previewOffset = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let rail = Rail(size: size, side: side)
            let index = min(Double(max(0, layout.count - 1)), max(0, scrollPosition + previewOffset))
            let cursor = layout.cursorPosition(index: index, boundaryBump: boundaryBump, height: size.height)
            drawScale(in: &context, rail: rail, cursor: cursor)
            let locked = layout.position(for: scrollPosition)
            if abs(previewOffset) > 0.01 && abs(locked - cursor) * size.height > 11 {
                let dot = Path(ellipseIn: rail.rect(at: locked, diameter: 7))
                context.fill(dot, with: .color(OSTheme.brandOrangeDeep))
                context.stroke(dot, with: .color(.white.opacity(0.75)), lineWidth: 1)
            }
            let number = layout.count == 0 ? "–" : String(format: "%02d", Int(index.rounded()) + 1)
            drawCursor(in: &context, rail: rail, cursor: cursor, number: number)
        }
    }

    private func drawScale(in context: inout GraphicsContext, rail: Rail, cursor: Double) {
        let start = VernierScaleLayout.tMin
        let end = VernierScaleLayout.tMax
        let track = rail.path(from: start, to: end)
        context.stroke(track, with: .color(.black.opacity(0.57)), lineWidth: 4.5)
        context.stroke(track, with: .color(Color(white: 0.78).opacity(0.78)), lineWidth: 1.6)
        if cursor > start && layout.count > 0 {
            let progress = rail.path(from: start, to: min(end, cursor))
            context.stroke(progress, with: .color(OSTheme.brandOrange.opacity(0.20)), lineWidth: 6)
            context.stroke(progress, with: .color(OSTheme.brandOrange.opacity(0.78)), lineWidth: 2.2)
        }

        for tick in layout.ticks {
            let light = tick.illumination(at: cursor)
            let major = tick.kind == .major
            let base = major ? 10.0 : (tick.kind == .half ? 6.5 : 4)
            let length = base + light * (major ? 4 : 2)
            let width = (major ? 1.5 : 1) + 0.45 * light
            let mark = rail.crossbar(at: tick.t, from: 2, to: 2 + length)
            let opacity = major ? 0.44 : 0.26
            let color = Color(red: 1, green: 1 - 0.31 * light, blue: 1 - 0.69 * light)
            context.stroke(mark, with: .color(.black.opacity(0.38)), lineWidth: width + 1.5)
            context.stroke(mark, with: .color(color.opacity(opacity + (0.95 - opacity) * light)), lineWidth: width)
        }

        for t in [start, end] {
            let cap = rail.crossbar(at: t, from: -6, to: 7)
            context.stroke(cap, with: .color(.black.opacity(0.7)), lineWidth: 4.5)
            context.stroke(cap, with: .color(.white.opacity(0.82)), lineWidth: 2)
            if layout.count >= 2 {
                let label = t == start ? "01" : String(format: "%02d", layout.count)
                let point = rail.point(t)
                let location = CGPoint(x: point.x, y: point.y + (t == start ? -25 : 25))
                let width = CGFloat(label.count) * 6.5 + 9
                let plate = CGRect(x: location.x - width / 2, y: location.y - 8, width: width, height: 16)
                context.fill(Path(roundedRect: plate, cornerRadius: 4), with: .color(.black.opacity(0.55)))
                let text = Text(label).font(.system(size: 10, weight: .semibold, design: .monospaced))
                context.draw(text.foregroundColor(.white.opacity(0.88)), at: location)
            }
        }
    }

    private func drawCursor(in context: inout GraphicsContext, rail: Rail, cursor: Double, number: String) {
        let point = rail.point(cursor)
        let glow = Path(ellipseIn: rail.rect(at: cursor, diameter: 44))
        context.fill(glow, with: .radialGradient(
            Gradient(colors: [OSTheme.brandOrange.opacity(0.78), OSTheme.brandOrange.opacity(0)]),
            center: point, startRadius: 2, endRadius: 22
        ))

        // Keep the number upright on both sides. The arrow follows the curve normal.
        let width = min(33, max(27, CGFloat(number.count) * 7 + 9))
        let x = rail.side == .right ? max(5, point.x - width - 6) : min(rail.size.width - width - 5, point.x + 6)
        let rect = CGRect(x: x, y: point.y - 10, width: width, height: 20)
        let pill = Path(roundedRect: rect, cornerRadius: 10)
        context.fill(pill, with: .linearGradient(
            Gradient(colors: [Color(white: 0.22).opacity(0.96), Color(white: 0.07).opacity(0.96)]),
            startPoint: rect.origin, endPoint: CGPoint(x: rect.minX, y: rect.maxY)
        ))
        context.stroke(pill, with: .color(OSTheme.brandOrange), lineWidth: 1.3)
        let fontSize = min(11.5, 39 / CGFloat(number.count))
        let text = Text(number).font(.system(size: fontSize, weight: .bold, design: .monospaced))
        context.draw(text.foregroundColor(.white), at: CGPoint(x: rect.midX, y: rect.midY))

        var arrow = Path()
        arrow.move(to: rail.point(cursor, across: -3.5, along: -7))
        arrow.addLine(to: rail.point(cursor, across: 10))
        arrow.addLine(to: rail.point(cursor, across: -3.5, along: 7))
        arrow.closeSubpath()
        context.stroke(arrow, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        context.fill(arrow, with: .color(OSTheme.brandOrange))
        context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
    }

    private struct Rail {
        let size: CGSize
        let side: SwitcherExpandSide

        // Quadratic Bézier with a 45 pt apex, mirrored about the panel center.
        func point(_ t: Double, across: CGFloat = 0, along: CGFloat = 0) -> CGPoint {
            let inset = 45 - 52 * (t - 0.5) * (t - 0.5)
            let slope = 52 * (1 - 2 * t) / size.height
            let length = hypot(1, slope)
            let x = inset + (across + along * slope) / length
            return CGPoint(x: side == .right ? x : size.width - x,
                           y: size.height * t + (along - across * slope) / length)
        }

        func path(from start: Double, to end: Double) -> Path {
            let a = point(start), b = point(end), mid = point((start + end) / 2)
            var path = Path()
            path.move(to: a)
            path.addQuadCurve(to: b, control: CGPoint(x: 2 * mid.x - (a.x + b.x) / 2, y: mid.y))
            return path
        }

        func crossbar(at t: Double, from start: CGFloat, to end: CGFloat) -> Path {
            var path = Path()
            path.move(to: point(t, across: start))
            path.addLine(to: point(t, across: end))
            return path
        }

        func rect(at t: Double, diameter: CGFloat) -> CGRect {
            let center = point(t)
            return CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        }
    }
}
