import AppKit
import Foundation

@MainActor
enum SpecularTests {
    enum Lighting { case flat, shared, local, speck, darkReflection }

    /// Same nominal RGB and same geometry. Only the reflected light changes.
    /// The ambiguous stripe is the multiplier, so both colors can be legal.
    static func scene(_ ink: [Int], _ mode: Lighting, target: Int = 2) -> CGImage {
        let w = 300, h = 100
        let centers = [30, 94, 158, 264]
        var bands = [[105,54,26], [23,23,23], [210,35,38], [199,154,50]]
        bands[target] = ink
        var bytes = [UInt8]()
        bytes.reserveCapacity(w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let index = centers.firstIndex { abs(x - $0) <= 9 }
                var rgb = index.map { bands[$0] } ?? [136,171,199]
                if abs(y - 50) > 44 {
                    rgb = [250,250,250]
                } else if (60...70).contains(y) && (mode == .shared || (mode == .local && index == target)) {
                    rgb = ink[0] - ink[2] > 40 ? [249,241,178] : [249,249,249]
                } else if mode == .speck && y == 50 && x == centers[target] {
                    rgb = [255,255,255]
                } else if mode == .darkReflection && index == target {
                    if (31...42).contains(y) { rgb = [88,91,93] }
                    if (57...70).contains(y) { rgb = [250,250,251] }
                }
                bytes.append(contentsOf: rgb.map { UInt8($0) })
                bytes.append(255)
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: 4*w, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                           CGBitmapInfo.byteOrder32Big.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func run(settings: AppSettings) {
        var failures = 0
        func check(_ ok: Bool, _ description: String, line: Int = #line) {
            if !ok { print("FAIL SpecularTests \(line) \(description)"); failures += 1 }
        }
        let a = CGPoint(x: 19, y: 50), b = CGPoint(x: 275, y: 50)
        let gray = [129,129,129], yellow = [217,185,48], white = [222,222,222]
        func scan(_ rgb: [Int], _ mode: Lighting, _ target: Int = 2) -> DetectionResult {
            let pixels = ImagePixels(image: scene(rgb, mode, target: target))!
            let result = ColorBandDetector.detect(pixels: pixels, pixelStart: a, pixelEnd: b)
            let reverse = ColorBandDetector.detect(pixels: pixels, pixelStart: b, pixelEnd: a)
            let colors = result.bands.map(\.color)
            check(reverse.bands.map(\.color) == Array(colors.reversed()), "Reverse \(mode) \(colors)")
            check(colors.count == 4, "Band count \(mode) \(colors)")
            return result
        }
        func expect(_ rgb: [Int], _ mode: Lighting, _ color: BandColor) {
            let result = scan(rgb, mode)
            let labels = result.bands.map { $0.color.rawValue }
            check(labels == ["Brown", "Black", color.rawValue, "Gold"], "\(mode) \(rgb) expected \(color) saw \(labels)")
        }
        for mode in [Lighting.flat, .shared, .speck] {
            expect(gray, mode, .gray)
            expect(yellow, mode, .yellow)
            expect(white, mode, .white)
        }
        expect(gray, .local, .silver)
        expect(yellow, .local, .gold)
        expect(white, .darkReflection, .silver)
        let digit = scan(gray, .local, 0)
        check(digit.bands.first?.color == .gray, "Metal is illegal as a digit")
        let silver = scan(gray, .local)
        let state = ResultState(detection: silver, speechSettings: settings)
        check(state.reading?.ohms == 0.1, "Silver multiplier")
        if let pair = state.entries[2].comparison {
            check(pair.primary == .silver && pair.alternate == .gray, "Alternative names")
            check((50...76).contains(pair.primaryPercent), "Relative scores")
            let sample = state.entries[2].sample
            state.setColor(pair.alternate, at: 2)
            check(state.reading?.ohms == 1e9 && state.entries[2].sample == sample, "Alternative and sample")
            state.reverse()
            check(state.entries[1].comparison?.primary == .silver, "Comparison follows physical band")
            state.setColor(pair.primary, at: 1)
            check(state.reading?.ohms == 0.1 && state.displayColors[2] == .silver, "Restore primary")
        } else { check(false, "Missing close match") }
        let ray = HoverDetector.matches(image: scene(gray, .local), cursor: CGPoint(x: 12, y: 50),
                                        sensitivity: 1, radius: 310, threshold: 40)
        check(ray.contains { $0.result.colors == [.brown,.black,.silver,.gold] },
              "Hover metal \(ray.prefix(3).map { $0.result.colors })")
        precondition(failures == 0, "Specular regression")
        print("PASS specular tests: shared and local glare, isolated noise, neutral and warm paint, metallic bands, legal roles, alternatives and Hover")
    }
}
