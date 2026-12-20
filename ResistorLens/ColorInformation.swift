import AppKit

/// Only a raw image pixel needs color classification. Known bands carry
/// their detected or selected identity alongside the appropriate RGB value.
struct ColorReading: Equatable {
    let rgb: RGB
    let color: BandColor
    let role: BandRole?

    init(_ value: RGB, color knownColor: BandColor? = nil, role: BandRole?) {
        func byte(_ v: Double) -> Double { min(255, max(0, v.rounded())) }
        let pixel = RGB(r: byte(value.r), g: byte(value.g), b: byte(value.b))
        rgb = pixel
        color = knownColor ?? ColorBandDetector.nearestColor(to: pixel)
        self.role = role
    }

    private var peak: Double { max(rgb.r, rgb.g, rgb.b) }
    var brightness: Double { peak / 255 }
    var saturation: Double { peak == 0 ? 0 : 1 - min(rgb.r, rgb.g, rgb.b) / peak }
    var components: String { "RGB  \(Int(rgb.r)), \(Int(rgb.g)), \(Int(rgb.b))" }

    private var tolerance: String? {
        guard let percent = color.tolerance else { return nil }
        let digits = percent.rounded() == percent ? String(Int(percent)) : String(percent)
        return digits + "%"
    }

    var reference: String {
        let powers = ["⁰", "¹", "²", "³", "⁴", "⁵", "⁶", "⁷", "⁸", "⁹"]
        let digit = color.digit.map(String.init) ?? "N/A"
        let power: String
        switch color {
        case .silver: power = "⁻²"
        case .gold: power = "⁻¹"
        default: power = color.digit.map { powers[$0] } ?? ""
        }
        let factor = power.isEmpty ? "N/A" : "10" + power
        let accuracy = tolerance.map { "±" + $0 } ?? "N/A"
        return "[\(digit)] × \(factor)  ·  \(accuracy)"
    }

    var decoded: String {
        switch role {
        case .digit:
            return "Digit = " + (color.digit.map(String.init) ?? "N/A")
        case .multiplier:
            guard let value = color.multiplier else { return "Multiplier = N/A" }
            let number = value.formatted(.number.locale(Locale(identifier: "en_US")))
            return "Multiplier = ×" + number
        case .tolerance:
            return "Tolerance = " + (tolerance ?? "N/A")
        case .temperature:
            return "Temp. = " + (color.ppmPerKelvin.map { "\($0) ppm/K" } ?? "N/A")
        case nil:
            return "No band"
        }
    }
}

/// Shared sRGB stops for the preview, standard swatches and inspector.
struct MetalFinish {
    let top: Int
    let highlight: CGFloat
    let bottom: Int
    static let gold = MetalFinish(top: 0xA67C00, highlight: 0.475, bottom: 0xFFD700)
    static let silver = MetalFinish(top: 0x5A626A, highlight: 0.425, bottom: 0x8E969E)

    static func ink(_ rgb: Int) -> CGColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor
    }
}

/// Coordinates are in macOS points. AppKit rasterizes at the display's native scale.
enum ColorPlot {
    static let size = CGSize(width: 350, height: 204)
    static let center = CGPoint(x: 94, y: 70)
    static let radius: CGFloat = 56
    static let neutral = CGRect(x: 221, y: 16, width: 26, height: 113)
    static let metal = CGRect(x: 289, y: 28, width: 26, height: 89)

    static func point(_ sector: CGFloat, radius r: CGFloat) -> CGPoint {
        let angle = sector * 2 * .pi / 7
        return CGPoint(x: center.x + r * sin(angle), y: center.y - r * cos(angle))
    }

    static func bandPoint(_ digit: Int, saturation: Double) -> CGPoint {
        // The centerline of a sector ends on a flat side, not at a vertex.
        point(CGFloat(digit) - 0.5, radius: radius * cos(.pi / 7) * CGFloat(saturation))
    }

    static func indicator(for reading: ColorReading) -> CGRect {
        let p: CGPoint
        switch reading.color {
        case .gold:
            p = CGPoint(x: metal.midX, y: metal.midY - metal.height * 0.5 * reading.saturation)
        case .silver:
            p = CGPoint(x: metal.midX, y: metal.maxY - metal.height * 0.5 * reading.brightness)
        case .black, .gray, .white:
            p = CGPoint(x: neutral.midX, y: neutral.maxY - neutral.height * reading.brightness)
        default:
            p = bandPoint(reading.color.digit ?? 0, saturation: reading.saturation)
        }
        return CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20)
    }

    static func frame(near cursor: CGPoint, in visible: CGRect) -> CGRect {
        let bounds = visible.insetBy(dx: 5, dy: 5)
        let x = cursor.x + 17 + size.width <= bounds.maxX ? cursor.x + 17 : cursor.x - 17 - size.width
        let y = cursor.y - 16 - size.height >= bounds.minY ? cursor.y - 16 - size.height : cursor.y + 16
        return CGRect(x: max(bounds.minX, min(x, bounds.maxX - size.width)),
                      y: max(bounds.minY, min(y, bounds.maxY - size.height)),
                      width: size.width, height: size.height)
    }
}

/// One noninteractive view is reused for the entire Option gesture.
final class ColorInformationView: NSView {
    override var isFlipped: Bool { true }
    var reading: ColorReading? {
        didSet {
            if reading != oldValue { needsDisplay = true }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let reading, let c = NSGraphicsContext.current?.cgContext else { return }
        Self.paint(reading, in: c)
    }

    /// Draw using a top-left origin, shared with the offscreen rendering tests.
    static func paint(_ reading: ColorReading, in c: CGContext) {
        let white = NSColor.white.cgColor
        let black = NSColor.black.cgColor
        let ink = MetalFinish.ink
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                   _ weight: NSFont.Weight = .semibold, align: NSTextAlignment = .center) {
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.white
            ])
            let s = string.size()
            let dx = align == .left ? 0 : (align == .right ? s.width : s.width / 2)
            string.draw(at: CGPoint(x: x - dx, y: y - s.height / 2))
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ color: CGColor, _ width: CGFloat) {
            c.setStrokeColor(color)
            c.setLineWidth(width)
            c.move(to: a)
            c.addLine(to: b)
            c.strokePath()
        }
        func fill(_ path: CGPath, from start: CGPoint, to end: CGPoint, colors: [Int], locations: [CGFloat] = []) {
            let stops = locations.isEmpty ? colors.indices.map { CGFloat($0) / CGFloat(colors.count - 1) } : locations
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                            colors: colors.map(ink) as CFArray, locations: stops) else { return }
            c.saveGState()
            c.addPath(path)
            c.clip()
            c.drawLinearGradient(gradient, start: start, end: end,
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            c.restoreGState()
        }
        func outline(_ path: CGPath, _ color: CGColor, _ width: CGFloat) {
            c.setStrokeColor(color)
            c.setLineWidth(width)
            c.addPath(path)
            c.strokePath()
        }

        c.saveGState()
        defer { c.restoreGState() }
        c.setLineJoin(.round)
        let bounds = CGRect(origin: .zero, size: ColorPlot.size)
        c.clear(bounds)
        let card = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                          cornerWidth: 12, cornerHeight: 12, transform: nil)
        c.setFillColor(black)
        c.addPath(card)
        c.fillPath()
        outline(card, ink(0x818996), 1)

        let colors = [0x8E4521, 0xFF171D, 0xFF7800, 0xFFDF00, 0x00BC45, 0x1955FF, 0xA832EE]
        let center = ColorPlot.center
        let radius = ColorPlot.radius
        var selected: CGPath?
        for i in colors.indices {
            let sector = CGMutablePath()
            sector.move(to: center)
            sector.addLine(to: ColorPlot.point(CGFloat(i), radius: radius))
            sector.addLine(to: ColorPlot.point(CGFloat(i + 1), radius: radius))
            sector.closeSubpath()
            fill(sector, from: center, to: ColorPlot.bandPoint(i + 1, saturation: 1),
                 colors: [0xD1D1D1, colors[i]])
            outline(sector, black, 1.2)
            if reading.color.digit == i + 1 { selected = sector }
            let p = ColorPlot.point(CGFloat(i) + 0.5, radius: 67)
            label(String(i + 1), p.x, p.y, 13, .bold)
        }
        let perimeter = CGMutablePath()
        perimeter.addLines(between: (0..<7).map { ColorPlot.point(CGFloat($0), radius: radius) })
        perimeter.closeSubpath()
        outline(perimeter, ink(0xDDDDDD), 0.9)
        if let selected { outline(selected, white, 1.6) }
        line(CGPoint(x: 182, y: 10), CGPoint(x: 182, y: 136), ink(0x434950), 1)

        func bar(_ rect: CGRect, _ stops: [Int]) {
            let path = CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            fill(path, from: CGPoint(x: rect.midX, y: rect.minY),
                 to: CGPoint(x: rect.midX, y: rect.maxY), colors: stops)
            outline(path, ink(0xABB3BC), 1)
        }
        let gray = ColorPlot.neutral
        bar(gray, [0xFFFFFF, 0x000000])
        label("9", 206, gray.minY + 1, 13, .bold)
        label("8", 206, gray.midY, 13, .bold)
        label("0", 206, gray.maxY - 1, 13, .bold)
        for tick in 1...3 {
            let y = gray.minY + gray.height * CGFloat(tick) / 4
            line(CGPoint(x: gray.maxX, y: y), CGPoint(x: gray.maxX + 5, y: y), white, 1)
        }
        let metal = ColorPlot.metal
        let path = CGPath(roundedRect: metal, cornerWidth: 4, cornerHeight: 4, transform: nil)
        let gold = MetalFinish.gold, silver = MetalFinish.silver
        fill(path, from: CGPoint(x: metal.midX, y: metal.minY),
             to: CGPoint(x: metal.midX, y: metal.maxY),
             colors: [gold.top, 0xFFFFFF, gold.bottom, silver.top, 0xFFFFFF, silver.bottom],
             locations: [0, gold.highlight / 2, 0.499, 0.501, (1 + silver.highlight) / 2, 1])
        outline(path, ink(0xABB3BC), 1)
        label("Gold", metal.midX, 11, 12, .bold)
        label("Silver", metal.midX, 134, 12, .bold)
        line(CGPoint(x: metal.minX - 4, y: metal.midY), CGPoint(x: metal.maxX + 4, y: metal.midY), white, 2)
        line(CGPoint(x: metal.minX, y: metal.midY), CGPoint(x: metal.maxX, y: metal.midY), black, 1)

        // The 2-point black stroke is inside the 20-point dot. The fine white
        // halo and center pin keep it readable over green, gray and black.
        let dot = ColorPlot.indicator(for: reading)
        c.setFillColor(white)
        c.fillEllipse(in: dot.insetBy(dx: -1, dy: -1))
        c.setFillColor(black)
        c.fillEllipse(in: dot)
        c.setFillColor(ink(0x27FF51))
        c.fillEllipse(in: dot.insetBy(dx: 2, dy: 2))
        c.setFillColor(black)
        c.fillEllipse(in: dot.insetBy(dx: 8, dy: 8))

        line(CGPoint(x: 12, y: 146), CGPoint(x: 338, y: 146), ink(0x484B51), 1)
        let swatch = CGPath(roundedRect: CGRect(x: 12, y: 154, width: 42, height: 42),
                            cornerWidth: 6, cornerHeight: 6, transform: nil)
        let rgb = reading.rgb
        c.setFillColor(NSColor(srgbRed: rgb.r / 255, green: rgb.g / 255, blue: rgb.b / 255, alpha: 1).cgColor)
        c.addPath(swatch)
        c.fillPath()
        outline(swatch, white, 1)
        label(reading.color.rawValue, 64, 159, 16, .bold, align: .left)
        label(reading.reference, 64, 176, 12, .medium, align: .left)
        label(reading.components, 64, 192, 12, .medium, align: .left)
        label(reading.decoded, 338, 159, 15, .bold, align: .right)
        label("Saturation \(Int((reading.saturation * 100).rounded()))%", 338, 176, 12, .medium, align: .right)
        label("Brightness \(Int((reading.brightness * 100).rounded()))%", 338, 192, 12, .medium, align: .right)
    }
}
