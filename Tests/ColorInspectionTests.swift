import AppKit
import SwiftUI

@MainActor
enum ColorInspectionTests {
    static func run(state: ResultState, crop: CapturedResistorCrop, samplePoint: CGPoint) {
        // Optimized Swift preconditions omit the failing source line in CI.
        // Report all mismatches, then fail the run before packaging.
        var failures = 0
        func check(_ condition: Bool, _ detail: @autoclosure () -> String = "", line: Int = #line) {
            if !condition {
                print("FAIL ColorInspectionTests.swift:\(line) \(detail())")
                failures += 1
            }
        }
        defer { precondition(failures == 0, "Inspector checks failed") }
        let red = ColorReading(RGB(r: 210, g: 35, b: 38), role: .digit(1))
        check(red.reference == "[2] × 10²  ·  ±2%" && red.decoded == "Digit = 2")
        check(red.components == "RGB  210, 35, 38")
        let orange = ColorReading(RGB(r: 244, g: 112, b: 18), role: .multiplier)
        check(orange.reference == "[3] × 10³  ·  N/A")
        check(orange.decoded == "Multiplier = ×1,000", orange.decoded)
        let gold = ColorReading(RGB(r: 199, g: 154, b: 50), role: .tolerance)
        let silver = ColorReading(RGB(r: 189, g: 191, b: 196), role: .tolerance)
        check(gold.reference == "[N/A] × 10⁻¹  ·  ±5%" && gold.decoded == "Tolerance = 5%")
        check(silver.reference == "[N/A] × 10⁻²  ·  ±10%" && silver.decoded == "Tolerance = 10%")
        check(ColorReading(gold.rgb, role: .digit(1)).decoded == "Digit = N/A")
        check(ColorReading(red.rgb, role: .temperature).decoded == "Temp. = 50 ppm/K")
        check(ColorReading(red.rgb, role: nil).decoded == "No band")
        check(ColorPlot.indicator(for: gold).midY < ColorPlot.metal.midY)
        check(ColorPlot.indicator(for: silver).midY > ColorPlot.metal.midY)
        for v: Double in [0, 129, 255] {
            let neutral = ColorReading(RGB(r: v, g: v, b: v), role: nil)
            check(neutral.saturation == 0)
            let dot = ColorPlot.indicator(for: neutral)
            check(dot.midX == ColorPlot.neutral.midX)
            check(abs(dot.midY - (ColorPlot.neutral.maxY - v / 255 * ColorPlot.neutral.height)) < 0.001)
        }
        var previous = -1.0
        for v: Double in [255, 210, 128, 0] {
            let blue = ColorReading(RGB(r: v, g: v, b: 255), color: .blue, role: .digit(1))
            let dot = ColorPlot.indicator(for: blue)
            let distance = hypot(dot.midX - ColorPlot.center.x, dot.midY - ColorPlot.center.y)
            check(distance > previous)
            previous = distance
        }
        if failures == 0 { print("PASS inspector digit, multiplier, tolerance, N/A, temperature, saturation and gradient zones") }

        check(ColorPlot.size == CGSize(width: 350, height: 204))
        for value in [red, orange, gold, silver] {
            let dot = ColorPlot.indicator(for: value)
            check(dot.size == CGSize(width: 20, height: 20))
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
            check(pixel(0).g < 50 && pixel(5).g > 220 && pixel(5).r < 90, "Rendered pin \(pixel(0)) and green dot \(pixel(5))")
            let chip = bitmap.color(x: Int(32 * scale), y: Int(170 * scale))
            check(abs(chip.r - value.rgb.r) < 5 && abs(chip.b - value.rgb.b) < 5, "Swatch \(chip) expected \(value.rgb)")
        }
        let display = CGRect(x: -1280, y: -400, width: 1280, height: 800)
        for x: CGFloat in [-1279, -640, -1] {
            for y: CGFloat in [-399, 0, 399] {
                let cursor = CGPoint(x: x, y: y)
                let frame = ColorPlot.frame(near: cursor, in: display)
                check(display.contains(frame) && !frame.contains(cursor))
            }
        }
        if failures == 0 { print("PASS rendered 350 by 204 readout, 20 by 20 indicator, sampled swatch and display edges") }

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
        let preview = sensor(.decoded(state.currentColors), x: 360, y: 100)
        let sample = sensor(.swatch(state.entries[2].sampledReading(role: .multiplier)), x: 0, y: 0)
        let standard = sensor(.swatch(ColorReading.standard(.green, role: .multiplier)), x: 90, y: 0)
        sample.setFrameSize(CGSize(width: 49, height: 24))
        standard.setFrameSize(CGSize(width: 49, height: 24))
        func inspect(_ view: NSView, _ point: CGPoint, option: Bool = true, down: Bool = false) -> ColorReading? {
            session.reading(in: window, at: view.convert(point, to: nil), optionDown: option, mouseDown: down)
        }
        let location = map.position(samplePoint)
        check(inspect(captured, location)?.rgb == red.rgb, "Zoomed sample \(String(describing: inspect(captured, location))) in \(captured.visibleRect)")
        check(inspect(captured, location)?.role == .multiplier)
        check(inspect(captured, location, option: false) == nil)
        check(inspect(captured, location, down: true) == nil)
        // Deliberately leave clipping disabled so visibleRect may extend
        // beyond an individual chip on macOS 14 and later.
        check(inspect(sample, CGPoint(x: 67, y: 12)) == nil, "Gap between adjacent swatches")
        let chipCenter = CGPoint(x: 24, y: 12)
        check(inspect(sample, chipCenter)?.rgb == red.rgb, "Original sample")
        check(inspect(standard, chipCenter)?.color == .green, "Standard color")
        check(inspect(standard, chipCenter)?.rgb == RGB(r: 0, g: 199, b: 31), "Green \(String(describing: inspect(standard, chipCenter)))")
        standard.source = .swatch(ColorReading.standard(.none, role: .tolerance))
        check(inspect(standard, chipCenter) == nil)
        sample.source = .swatch(BandEntry(nil).sampledReading(role: .digit(1)))
        check(inspect(sample, chipCenter) == nil)
        if failures == 0 { print("PASS Option on zoomed capture and both swatches, release, drag suppression and absent colors") }

        let layout = IllustrationLayout(size: size, count: 4)
        let x = layout.body.minX + layout.width * layout.centers[2]
        let middle = CGPoint(x: x, y: layout.body.midY)
        let highlight = CGPoint(x: x, y: layout.body.minY + layout.height * 0.35)
        check(inspect(preview, middle)?.color == .red && inspect(preview, middle)?.role == .multiplier)
        check(inspect(preview, middle)?.rgb == RGB(r: 255, g: 0, b: 0))
        check(inspect(preview, highlight) == inspect(preview, middle), "Highlight changed decoded RGB")
        check(inspect(preview, .zero) == nil)
        check(inspect(preview, CGPoint(x: layout.body.midX + 0.14 * layout.width, y: middle.y)) == nil,
              "Ceramic gap must not report a band")
        preview.source = .decoded([.yellow, .violet, .green, .gold])
        check(inspect(preview, middle)?.rgb == RGB(r: 0, g: 199, b: 31), "Refresh preview on band edits")
        for missing in [BandColor.unknown, .none] {
            preview.source = .decoded([.yellow, .violet, missing, .gold])
            check(inspect(preview, middle) == nil)
        }
        for count in 4...6 {
            let layout = IllustrationLayout(size: size, count: count)
            let source = InspectionSource.decoded(Array(repeating: .red, count: count))
            let v16 = 1.56 * max(12, min(19, layout.width / 19))
            check(abs(layout.bandWidth - 1.2 * v16) < 0.001)
            for (index, center) in layout.centers.enumerated() {
                let p = CGPoint(x: layout.body.minX + center * layout.width, y: layout.body.midY)
                let reading = source.reading(at: p, size: size)
                check(reading?.role == BandRole.at(index, total: count), "Band \(index + 1) of \(count)")
                let inside = CGPoint(x: p.x + layout.bandWidth / 2 - 0.5, y: p.y)
                let outside = CGPoint(x: inside.x + 1, y: p.y)
                check(source.reading(at: inside, size: size) == reading, "Wider edge excluded")
                check(source.reading(at: outside, size: size) == nil, "Outside edge included")
            }
        }
        if failures == 0 { print("PASS decoded values across highlights, wider edges, gaps, edits and 4/5/6-band roles") }

        let palette: [BandColor] = [.black, .brown, .red, .orange, .yellow, .green, .blue, .violet,
                                    .gray, .white, .silver, .gold, .unknown, .none]
        check(palette.map(\.previewLabel) == ["Blk", "Brn", "Red", "Orng", "Yel", "Grn", "Blu",
                                             "Viol", "Gry", "Wht", "Slv", "Gld", "?", "None"])
        for count in 4...6 {
            for w: CGFloat in [280, 340, 560] {
                let bounds = CGRect(x: 0, y: 0, width: w, height: 150)
                let geometry = IllustrationLayout(size: bounds.size, count: count)
                let view = ResistorIllustration(colors: Array(repeating: .orange, count: count),
                                               highContrastEdges: true)
                    .frame(width: w, height: 150)
                let labels = ImageRenderer(content: view)
                labels.scale = 2
                guard let image = labels.cgImage, let pixels = ImagePixels(image: image) else {
                    check(false, "Failed to render preview labels")
                    continue
                }
                var right: CGFloat = 0
                for index in geometry.centers.indices {
                    let frame = geometry.labelFrame(at: index)
                    check(bounds.contains(frame) && frame.minY > geometry.body.maxY && frame.minX > right)
                    check(geometry.band(at: CGPoint(x: frame.midX, y: geometry.body.midY)) == index)
                    check(geometry.band(at: CGPoint(x: frame.midX, y: frame.midY)) == nil)
                    right = frame.maxX
                    var ink = 0
                    for y in Int(frame.minY * 2)..<Int(frame.maxY * 2) {
                        for x in Int(frame.minX * 2)..<Int(frame.maxX * 2) {
                            if pixels.bytes[4 * (y * pixels.width + x) + 3] > 128 { ink += 1 }
                        }
                    }
                    check(ink > 30, "Missing label \(index + 1) of \(count) at width \(w)")
                }
            }
        }
        if failures == 0 { print("PASS preview abbreviations and rendered label alignment at three widths with 4/5/6 bands") }

        // A gray sample can be detected as silver by its surface. A manual
        // correction to white must change only the standard and the preview.
        let gray = RGB(r: 118, g: 118, b: 118)
        var entry = BandEntry(BandEstimate(color: .silver, confidencePercent: 70, sample: gray))
        entry.color = .white
        sample.source = .swatch(entry.sampledReading(role: .multiplier))
        standard.source = .swatch(ColorReading.standard(entry.color, role: .multiplier))
        check(inspect(sample, chipCenter)?.color == .silver && inspect(sample, chipCenter)?.rgb == gray)
        check(inspect(standard, chipCenter)?.color == .white)
        check(inspect(sample, chipCenter)?.decoded == "Multiplier = ×0.01")
        if failures == 0 { print("PASS sampled metal retains detection and RGB independently of standard edits") }

        check(MetalFinish.gold.top == 0xA67C00 && MetalFinish.gold.bottom == 0xFFD700)
        check(MetalFinish.silver.top == 0x5A626A && MetalFinish.silver.bottom == 0x8E969E)
        let bands: [BandColor] = [.yellow, .gray, .silver, .gold]
        preview.source = .decoded(bands)
        let renderer = ImageRenderer(content: ResistorIllustration(colors: bands, highContrastEdges: true)
            .frame(width: size.width, height: size.height))
        renderer.scale = 2
        guard let image = renderer.cgImage, let art = ImagePixels(image: image) else {
            check(false, "Preview rendering failed")
            return
        }
        for i in [2, 3] {
            let color = bands[i]
            let role = BandRole.at(i, total: 4)
            let reference = ColorReading.standard(color, role: role)
            standard.source = .swatch(reference)
            let cx = layout.body.minX + layout.width * layout.centers[i]
            func at(_ fraction: CGFloat) -> CGPoint {
                CGPoint(x: cx, y: layout.body.minY + layout.height * fraction)
            }
            let highlight: CGFloat = color == .gold ? 0.475 : 0.425
            for y: CGFloat in [0.15, highlight, 0.85] {
                check(inspect(preview, at(y)) == reference && reference?.color == color)
                check(inspect(standard, CGPoint(x: 24, y: 24*y)) == reference)
                let pixel = art.color(x: Int(cx * 2), y: Int(at(y).y * 2))
                if y == highlight {
                    check(min(pixel.r, pixel.g, pixel.b) > 235, "Missing white center \(color): \(pixel)")
                } else if color == .gold {
                    if y < highlight {
                        check(pixel.r < 225 && pixel.r > pixel.g && pixel.b < 145, "Dark gold \(pixel)")
                    } else {
                        check(pixel.r > 235 && pixel.g > 200 && pixel.b < 145, "Bright gold \(pixel)")
                    }
                } else {
                    check(pixel.b > pixel.r && pixel.r < 205, "Cool silver \(pixel)")
                }
            }
        }
        if failures == 0 { print("PASS rendered vertical silver and gold gradients at 2x with constant Option readings") }
    }
}
