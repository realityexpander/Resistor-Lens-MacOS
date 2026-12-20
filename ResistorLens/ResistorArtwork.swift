import AppKit
import SwiftUI

enum SchematicIcon {
    /// A monochrome template lets the system invert the mark in a selected menu.
    static let menu: NSImage = {
        let image = NSImage(size: NSSize(width: 28, height: 16), flipped: false) { _ in
            let line = NSBezierPath()
            line.move(to: CGPoint(x: 1, y: 8))
            for (x, y) in [(5,8), (6.5,13), (9.5,3), (12.5,13), (15.5,3),
                           (18.5,13), (21.5,3), (23,8), (27,8)] as [(CGFloat, CGFloat)] {
                line.line(to: CGPoint(x: x, y: y))
            }
            line.lineWidth = 1.85
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            NSColor.black.setStroke()
            line.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Resistor Radar"
        return image
    }()
}

/// Both cursors use the same contact ring. Coordinates increase downwards.
enum ResistorPointer {
    @MainActor static let manual: NSCursor = {
        let hotspot = NSPoint(x: 7, y: 7)
        let image = NSImage(size: NSSize(width: 38, height: 38), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: c, at: hotspot, angle: .pi / 4)
            return true
        }
        return NSCursor(image: image, hotSpot: hotspot)
    }()

    static func draw(in c: CGContext, at point: CGPoint, angle: CGFloat) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: angle)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        let line: [CGPoint] = [
            .zero, CGPoint(x: 6, y: 0), CGPoint(x: 8, y: -6), CGPoint(x: 12, y: 6),
            CGPoint(x: 16, y: -6), CGPoint(x: 20, y: 6), CGPoint(x: 24, y: -6),
            CGPoint(x: 28, y: 6), CGPoint(x: 30, y: 0), CGPoint(x: 35, y: 0)
        ]
        let yellow = NSColor(calibratedRed: 1, green: 0.86, blue: 0.06, alpha: 1)
        for (color, width) in [(NSColor.black, CGFloat(6)), (yellow, CGFloat(3))] {
            c.setStrokeColor(color.cgColor)
            c.setLineWidth(width)
            c.addLines(between: line)
            c.strokePath()
        }
        c.setStrokeColor(NSColor.black.cgColor)
        c.setLineWidth(1.5)
        for (color, r) in [(NSColor.white, CGFloat(5)), (yellow, CGFloat(2.7))] {
            let dot = CGRect(x: -r, y: -r, width: 2*r, height: 2*r)
            c.setFillColor(color.cgColor)
            c.fillEllipse(in: dot)
            c.strokeEllipse(in: dot)
        }
    }
}

/// The end caps rise above the narrower ceramic waist. All pigment and
/// reflections share the same clipping path, including on the two shoulders.
private struct AxialBody: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var path = Path()
        path.move(to: point(0, 0.5))
        path.addCurve(to: point(0.18, 0), control1: point(0, 0.22), control2: point(0.08, 0))
        path.addCurve(to: point(0.32, 0.085), control1: point(0.24, 0), control2: point(0.26, 0.085))
        path.addLine(to: point(0.68, 0.085))
        path.addCurve(to: point(0.82, 0), control1: point(0.74, 0.085), control2: point(0.76, 0))
        path.addCurve(to: point(1, 0.5), control1: point(0.92, 0), control2: point(1, 0.22))
        path.addCurve(to: point(0.82, 1), control1: point(1, 0.78), control2: point(0.92, 1))
        path.addCurve(to: point(0.68, 0.915), control1: point(0.76, 1), control2: point(0.74, 0.915))
        path.addLine(to: point(0.32, 0.915))
        path.addCurve(to: point(0.18, 1), control1: point(0.26, 0.915), control2: point(0.24, 1))
        path.addCurve(to: point(0, 0.5), control1: point(0.08, 1), control2: point(0, 0.78))
        path.closeSubpath()
        return path
    }
}

/// Use the same band locations for display and Option inspection.
struct IllustrationLayout {
    let size: CGSize
    let width: CGFloat
    let height: CGFloat
    let bandWidth: CGFloat
    let labelWidth: CGFloat
    let centers: [CGFloat]

    init(size: CGSize, count: Int) {
        self.size = size
        width = min(415, size.width * 0.77)
        height = min(108, width * 0.35)
        let baseWidth = max(12, min(19, width / 19))
        let pitch: CGFloat = count == 6 ? 0.12 : (count == 5 ? 0.14 : 0.17)
        // Leave a three-point gap between adjacent labels and between painted bands.
        let available = max(1, width * pitch - 3)
        labelWidth = available
        bandWidth = min(baseWidth * 1.56 * 1.20, available)
        switch count {
        case 4: centers = [0.19, 0.36, 0.53, 0.79]
        case 5: centers = [0.15, 0.29, 0.43, 0.57, 0.80]
        case 6: centers = [0.13, 0.25, 0.37, 0.49, 0.69, 0.83]
        default: centers = []
        }
    }

    var body: CGRect {
        // Reserve space under the body without shrinking the preview or its bands.
        CGRect(x: (size.width - width) / 2, y: (size.height - height - 18) / 2,
               width: width, height: height)
    }

    func labelFrame(at index: Int) -> CGRect {
        CGRect(x: body.minX + centers[index] * width - labelWidth / 2,
               y: body.maxY + 6, width: labelWidth, height: 16)
    }

    func band(at point: CGPoint) -> Int? {
        guard AxialBody().path(in: body).contains(point) else { return nil }
        return centers.firstIndex { abs(body.minX + width * $0 - point.x) <= bandWidth / 2 }
    }
}

extension BandColor {
    var previewLabel: String {
        switch self {
        case .black: return "Blk"
        case .brown: return "Brn"
        case .red: return "Red"
        case .orange: return "Orng"
        case .yellow: return "Yel"
        case .green: return "Grn"
        case .blue: return "Blu"
        case .violet: return "Viol"
        case .gray: return "Gry"
        case .white: return "Wht"
        case .silver: return "Slv"
        case .gold: return "Gld"
        case .unknown: return "?"
        case .none: return "None"
        }
    }

    // Only the artwork uses the metallic finish. The underlying reference
    // value remains constant across the white reflection and the edges.
    var isMetal: Bool { self == .gold || self == .silver }

    var standardFill: AnyShapeStyle {
        guard isMetal else { return AnyShapeStyle(swatch) }
        let finish = self == .gold ? MetalFinish.gold : MetalFinish.silver
        return AnyShapeStyle(LinearGradient(stops: [
            .init(color: Color(cgColor: MetalFinish.ink(finish.top)), location: 0),
            .init(color: .white, location: finish.highlight),
            .init(color: Color(cgColor: MetalFinish.ink(finish.bottom)), location: 1)
        ], startPoint: .top, endPoint: .bottom))
    }
}

struct ResistorIllustration: View {
    let colors: [BandColor]
    let highContrastEdges: Bool

    private var ceramic: LinearGradient {
        LinearGradient(stops: [
            .init(color: Color(white: 0.58), location: 0),
            .init(color: Color(white: 0.85), location: 0.18),
            .init(color: Color(white: 0.98), location: 0.35),
            .init(color: Color(white: 0.87), location: 0.48),
            .init(color: Color(white: 0.70), location: 0.76),
            .init(color: Color(white: 0.47), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    private func band(_ color: BandColor) -> some View {
        Rectangle()
            .fill(color.standardFill)
            .overlay {
                if !color.isMetal {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.20), location: 0),
                        .init(color: .white.opacity(0.16), location: 0.35),
                        .init(color: .clear, location: 0.50),
                        .init(color: .black.opacity(0.32), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay {
                Rectangle().strokeBorder(.black.opacity(0.8), lineWidth: 1)
                if highContrastEdges {
                    Rectangle().strokeBorder(.white, lineWidth: 1.5).padding(.horizontal, 1)
                }
            }
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = IllustrationLayout(size: geometry.size, count: colors.count)
            let width = layout.width
            let height = layout.height
            let centers = layout.centers
            let bandWidth = layout.bandWidth
            ZStack {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(LinearGradient(colors: [Color(white: 0.48), .white, Color(white: 0.78),
                                                  Color(white: 0.38)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(.black.opacity(0.85), lineWidth: 1.5))
                    .frame(width: geometry.size.width * 0.98, height: height * 0.23)

                ZStack {
                    ceramic
                    ForEach([CGFloat(0.08), CGFloat(0.92)], id: \.self) { x in
                        Ellipse().fill(.white.opacity(0.82))
                            .frame(width: width * 0.068, height: height * 0.21)
                            .blur(radius: 5)
                            .position(x: x * width, y: height * 0.35)
                    }
                    ForEach(centers.indices, id: \.self) { index in
                        if colors[index] != .none {
                            band(colors[index])
                                .frame(width: bandWidth, height: height + 4)
                                .position(x: width * centers[index], y: height / 2)
                        }
                    }
                }
                .frame(width: width, height: height)
                .clipShape(AxialBody())
                .overlay(AxialBody().stroke(.black.opacity(0.88), lineWidth: 1.8))
                .shadow(color: .black.opacity(0.17), radius: 4, y: 4)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .position(x: layout.body.midX, y: layout.body.midY)

            ForEach(centers.indices, id: \.self) { index in
                let frame = layout.labelFrame(at: index)
                Text(colors[index].previewLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Illustration of \(colors.count)-band resistor. \(colors.map(\.rawValue).joined(separator: ", "))")
    }
}
