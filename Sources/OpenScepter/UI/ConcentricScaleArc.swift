import OpenScepterCore
import SwiftUI

/// The two rings share one continuous phase. Only their projected radii differ.
struct ConcentricDrumLayout {
    static let cardRadius = 214.0
    static let scaleRadius = 120.0
    static let anglePerItem = 0.30
    static let horizon = 4.2

    let count: Int
    let scrollPosition: Double
    let entrance: Double
    let boundaryBump: Double

    var fan: Double { 0.28 + 0.72 * entrance }

    func angle(at index: Double) -> Double {
        (index - scrollPosition) * Self.anglePerItem
    }

    func offset(at index: Double, radius: Double) -> Double {
        sin(angle(at: index)) * radius * fan + boundaryBump
    }

    func visibility(at index: Double) -> Double {
        let distance = abs(index - scrollPosition)
        guard distance < Self.horizon else { return 0 }
        return (1 + cos(.pi * distance / Self.horizon)) / 2
    }

    /// Integer quarter steps avoid cumulative rounding errors and keep work bounded
    /// to the local window even when the session list contains thousands of items.
    var visibleQuarters: Range<Int> {
        guard count > 0 else { return 0..<0 }
        let first = max(0, Int(ceil((scrollPosition - Self.horizon) * 4)))
        let last = min((count - 1) * 4, Int(floor((scrollPosition + Self.horizon) * 4)))
        return first..<max(first, last + 1)
    }

    var readout: String {
        guard count > 0 else { return "–" }
        let nearest = min(count - 1, max(0, Int(scrollPosition.rounded())))
        return String(format: "%02ld", nearest + 1)
    }

    func tick(at quarter: Int, hoveredIndex: Int?) -> Tick {
        let index = Double(quarter) / 4
        let major = quarter.isMultiple(of: 4)
        let hovered = major && quarter / 4 == hoveredIndex
        let distance = abs(index - scrollPosition)
        let focus = max(0, 1 - distance / 0.48)
        let light = max(hovered ? 0.80 : 0, focus * focus * (3 - 2 * focus))
        let baseLength = major ? 10.0 : (quarter.isMultiple(of: 2) ? 6.5 : 4)
        let fade = visibility(at: index)
        let opacity = (major ? 0.72 : 0.43) + (major ? 0.28 : 0.57) * light
        return Tick(
            y: offset(at: index, radius: Self.scaleRadius),
            length: baseLength + (major ? 5 : 2) * light,
            width: (major ? 1.5 : 1) + 0.6 * light,
            opacity: (hovered ? sqrt(fade) : fade) * opacity,
            light: light
        )
    }

    struct Tick: Equatable {
        let y: Double
        let length: Double
        let width: Double
        let opacity: Double
        let light: Double
    }
}

struct ConcentricScaleArc: View {
    let drum: ConcentricDrumLayout
    let side: SwitcherExpandSide
    let hoveredIndex: Int?

    var body: some View {
        Canvas { context, size in
            let arc = Crescent(size: size, side: side)
            drawHairline(in: &context, arc: arc)
            for quarter in drum.visibleQuarters {
                let tick = drum.tick(at: quarter, hoveredIndex: hoveredIndex)
                let mark = arc.mark(y: tick.y, length: tick.length)
                let color = Color(red: 0.95, green: 0.95 - 0.43 * tick.light, blue: 0.95 - 0.78 * tick.light)
                context.stroke(mark, with: .color(.black.opacity(0.65 * tick.opacity)),
                               style: StrokeStyle(lineWidth: tick.width + 1, lineCap: .round))
                context.stroke(mark, with: .color(color.opacity(tick.opacity)),
                               style: StrokeStyle(lineWidth: tick.width, lineCap: .round))
            }
            drawFixedPointer(in: &context, arc: arc)
        }
        .opacity(drum.entrance)
        .allowsHitTesting(false)
    }

    private func drawHairline(in context: inout GraphicsContext, arc: Crescent) {
        guard drum.count > 1 else { return }
        // Taper the thread just beyond the first and last marks, without phantom ticks.
        let lower = max(-0.45, drum.scrollPosition - ConcentricDrumLayout.horizon)
        let upper = min(Double(drum.count - 1) + 0.45, drum.scrollPosition + ConcentricDrumLayout.horizon)
        let start = drum.offset(at: lower, radius: ConcentricDrumLayout.scaleRadius)
        let end = drum.offset(at: upper, radius: ConcentricDrumLayout.scaleRadius)
        guard end > start else { return }
        let stops = (0...32).map { step -> Gradient.Stop in
            let s = lower + (upper - lower) * Double(step) / 32
            let y = drum.offset(at: s, radius: ConcentricDrumLayout.scaleRadius)
            let taper = max(0, min(1, min(s - lower, upper - s) / 0.45))
            return .init(color: Color(white: 0.61).opacity(0.65 * drum.visibility(at: s) * taper),
                         location: (y - start) / (end - start))
        }
        context.stroke(arc.path(from: start, to: end), with: .linearGradient(
            Gradient(stops: stops), startPoint: arc.point(y: start), endPoint: arc.point(y: end)
        ), lineWidth: 1.1)
    }

    private func drawFixedPointer(in context: inout GraphicsContext, arc: Crescent) {
        let tip = arc.point(y: 0)
        let glow = CGRect(x: tip.x - 20, y: tip.y - 20, width: 40, height: 40)
        context.fill(Path(ellipseIn: glow), with: .radialGradient(
            Gradient(colors: [OSTheme.brandOrange.opacity(0.6), OSTheme.brandOrange.opacity(0)]),
            center: tip, startRadius: 1, endRadius: 20
        ))

        let back = tip.x - arc.sign * 11
        var arrow = Path()
        arrow.move(to: CGPoint(x: back, y: tip.y - 6))
        arrow.addLine(to: tip)
        arrow.addLine(to: CGPoint(x: back, y: tip.y + 6))
        arrow.closeSubpath()
        context.fill(arrow, with: .color(OSTheme.brandOrange))
        context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))

        let center = CGPoint(x: tip.x - arc.sign * 26, y: tip.y)
        let rect = CGRect(x: center.x - 13, y: center.y - 9.5, width: 26, height: 19)
        let pill = Path(roundedRect: rect, cornerRadius: 9.5)
        context.fill(pill, with: .color(Color(white: 0.11).opacity(0.94)))
        context.stroke(pill, with: .color(OSTheme.brandOrange), lineWidth: 1.2)
        let number = drum.readout
        let text = Text(number).font(.system(size: min(11, 33 / CGFloat(number.count)),
                                             weight: .bold, design: .monospaced))
        context.draw(text.foregroundColor(.white), at: center)
    }

    /// Local quadratic arc. Its apex stays 45 pt from the near edge, preserving
    /// the 51 pt pointer-to-rail distance and 48 pt rail-to-card gap.
    private struct Crescent {
        let size: CGSize
        let side: SwitcherExpandSide
        var sign: CGFloat { side == .right ? 1 : -1 }

        func point(y: CGFloat) -> CGPoint {
            let u = y / ConcentricDrumLayout.scaleRadius
            let inset = 45 - 15 * u * u
            return CGPoint(x: side == .right ? inset : size.width - inset, y: size.height / 2 + y)
        }

        func mark(y: CGFloat, length: CGFloat) -> Path {
            let root = point(y: y)
            let slope = -30 * y / pow(ConcentricDrumLayout.scaleRadius, 2)
            let dx = length / hypot(1, slope)
            var path = Path()
            path.move(to: root)
            path.addLine(to: CGPoint(x: root.x + sign * dx, y: root.y - slope * dx))
            return path
        }

        func path(from start: CGFloat, to end: CGFloat) -> Path {
            let a = point(y: start), b = point(y: end), mid = point(y: (start + end) / 2)
            var path = Path()
            path.move(to: a)
            path.addQuadCurve(to: b, control: CGPoint(x: 2 * mid.x - (a.x + b.x) / 2, y: mid.y))
            return path
        }
    }
}
