import AppKit
import SwiftUI

@MainActor
enum ColorInspectionTests {
    static func run(state: ResultState, crop: CapturedResistorCrop, samplePoint: CGPoint) {
        let red = ColorReading(RGB(r: 210, g: 35, b: 38), role: .digit(1))
        precondition(red.reference == "[2] × 10²  ·  ±2%" && red.decoded == "Digit = 2")
        precondition(red.components == "RGB  210, 35, 38")
        let orange = ColorReading(RGB(r: 244, g: 112, b: 18), role: .multiplier)
        precondition(orange.reference == "[3] × 10³  ·  N/A")
        precondition(orange.decoded == "Multiplier = ×1,000")
        let gold = ColorReading(RGB(r: 199, g: 154, b: 50), role: .tolerance)
        let silver = ColorReading(RGB(r: 189, g: 191, b: 196), role: .tolerance)
        precondition(gold.reference == "[N/A] × 10⁻¹  ·  ±5%" && gold.decoded == "Tolerance = 5%")
        precondition(silver.reference == "[N/A] × 10⁻²  ·  ±10%" && silver.decoded == "Tolerance = 10%")
        precondition(ColorReading(gold.rgb, role: .digit(1)).decoded == "Digit = N/A")
        precondition(ColorReading(red.rgb, role: .temperature).decoded == "Temp. = 50 ppm/K")
        precondition(ColorReading(red.rgb, role: nil).decoded == "No band")
        precondition(ColorPlot.indicator(for: gold).midY < ColorPlot.metal.midY)
        precondition(ColorPlot.indicator(for: silver).midY > ColorPlot.metal.midY)
        for v: Double in [0, 129, 255] {
            let neutral = ColorReading(RGB(r: v, g: v, b: v), role: nil)
            precondition(neutral.saturation == 0)
            let dot = ColorPlot.indicator(for: neutral)
            precondition(dot.midX == ColorPlot.neutral.midX)
            precondition(abs(dot.midY - (ColorPlot.neutral.maxY - v / 255 * ColorPlot.neutral.height)) < 0.001)
        }
        var previous = -1.0
        for v: Double in [255, 210, 128, 0] {
            let blue = ColorReading(RGB(r: v, g: v, b: 255), color: .blue, role: .digit(1))
            let dot = ColorPlot.indicator(for: blue)
            let distance = hypot(dot.midX - ColorPlot.center.x, dot.midY - ColorPlot.center.y)
            precondition(distance > previous)
            previous = distance
        }
        print("PASS inspector digit, multiplier, tolerance, N/A, temperature, saturation and gradient zones")

        precondition(ColorPlot.size == CGSize(width: 350, height: 204))
        for value in [red, orange, gold, silver] {
            let dot = ColorPlot.indicator(for: value)
            precondition(dot.size == CGSize(width: 20, height: 20))
            let image = NSImage(size: ColorPlot.size, flipped: true) { _ in
                guard let c = NSGraphicsContext.current?.cgContext else { return false }
                ColorInformationView.paint(value, in: c)
                return true
            }
            let bitmap = ImagePixels(image: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)!
            let scale = Double(bitmap.width) / ColorPlot.size.width
            func pixel(_ dx: Double) -> RGB {
                bitmap.color(x: Int((dot.midX + dx) * scale), y: Int(dot.midY * scale))
            }
            precondition(pixel(0).g < 50 && pixel(5).g > 220 && pixel(5).r < 90, "Rendered pin and green dot")
            let chip = bitmap.color(x: Int(32 * scale), y: Int(170 * scale))
            precondition(abs(chip.r - value.rgb.r) < 5 && abs(chip.b - value.rgb.b) < 5)
        }
        let display = CGRect(x: -1280, y: -400, width: 1280, height: 800)
        for x: CGFloat in [-1279, -640, -1] {
            for y: CGFloat in [-399, 0, 399] {
                let cursor = CGPoint(x: x, y: y)
                let frame = ColorPlot.frame(near: cursor, in: display)
                precondition(display.contains(frame) && !frame.contains(cursor))
            }
        }
        print("PASS rendered 350 by 204 readout, 20 by 20 indicator, sampled swatch and display edges")

        // Real AppKit coordinate conversion, including moving from one target
        // to another with the Option key already down. No events are posted.
        let session = state.inspection
        let window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 800, height: 260),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { session.stop(); window.close() }
        let size = CGSize(width: 340, height: 150)
        let map = MagnifierTransform(imageSize: crop.pixelSize, viewport: size,
                                     zoom: 2, pan: CGSize(width: 12, height: -6))
        func sensor(_ source: InspectionSource, x: CGFloat, y: CGFloat) -> ColorInspector.Sensor {
            let view = ColorInspector.Sensor(frame: CGRect(origin: CGPoint(x: x, y: y), size: size))
            view.session = session
            view.source = source
            window.contentView!.addSubview(view)
            return view
        }
        let captured = sensor(.captured(crop, map, state), x: 0, y: 100)
        let preview = sensor(.decoded(state.currentColors, false), x: 360, y: 100)
        let sample = sensor(.sample(state.entries[2].sample, .multiplier), x: 0, y: 0)
        let standard = sensor(.standard(.green, .multiplier), x: 90, y: 0)
        sample.setFrameSize(CGSize(width: 49, height: 24))
        standard.setFrameSize(CGSize(width: 49, height: 24))
        func inspect(_ view: NSView, _ point: CGPoint, option: Bool = true, down: Bool = false) -> ColorReading? {
            session.reading(in: window, at: view.convert(point, to: nil), optionDown: option, mouseDown: down)
        }
        let location = map.position(samplePoint)
        precondition(inspect(captured, location)?.rgb == red.rgb, "Zoomed capture sample")
        precondition(inspect(captured, location)?.role == .multiplier)
        precondition(inspect(captured, location, option: false) == nil)
        precondition(inspect(captured, location, down: true) == nil)
        let chipCenter = CGPoint(x: 24, y: 12)
        precondition(inspect(sample, chipCenter)?.rgb == red.rgb, "Original sample")
        precondition(inspect(standard, chipCenter)?.color == .green, "Standard color")
        precondition(inspect(standard, chipCenter)?.rgb == RGB(r: 0, g: 199, b: 31))
        standard.source = .standard(.none, .tolerance)
        precondition(inspect(standard, chipCenter) == nil)
        sample.source = .sample(nil, .digit(1))
        precondition(inspect(sample, chipCenter) == nil)
        print("PASS Option on zoomed capture and both swatches, release, drag suppression and absent colors")

        let layout = IllustrationLayout(size: size, count: 4)
        let x = layout.body.minX + layout.width * layout.centers[2]
        let middle = CGPoint(x: x, y: layout.body.midY)
        let highlight = CGPoint(x: x, y: layout.body.minY + layout.height * 0.35)
        precondition(inspect(preview, middle)?.color == .red && inspect(preview, middle)?.role == .multiplier)
        let sampledRed = inspect(preview, middle)!.rgb
        precondition(sampledRed.r > 240 && sampledRed.g < 25 && sampledRed.b < 25)
        precondition(inspect(preview, highlight)!.rgb.g > sampledRed.g)
        precondition(inspect(preview, .zero) == nil)
        preview.source = .decoded([.yellow, .violet, .green, .gold], true)
        precondition(inspect(preview, middle)!.rgb.g > 180, "Discard stale preview on band edits")
        let cache = PreviewPixels()
        for count in 4...6 {
            let layout = IllustrationLayout(size: size, count: count)
            let source = InspectionSource.decoded(Array(repeating: .red, count: count), false)
            for (index, center) in layout.centers.enumerated() {
                let p = CGPoint(x: layout.body.minX + center * layout.width, y: layout.body.midY)
                let reading = source.reading(at: p, size: size, scale: 2, cache: cache)
                precondition(reading?.role == BandRole.at(index, total: count))
            }
        }
        print("PASS Option on decoded bands, highlight RGB, cache invalidation and all 4/5/6-band roles at 2x")
    }
}
