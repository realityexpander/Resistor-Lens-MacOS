import AppKit

@main
struct HoverDetectorTests {
    static let center = CGPoint(x: 140, y: 140)
    static let four: [BandColor] = [.yellow, .violet, .red, .gold]
    static let five: [BandColor] = [.brown, .black, .black, .red, .gold]
    static let six: [BandColor] = [.yellow, .violet, .black, .orange, .gold, .red]

    private static func pigment(_ color: BandColor) -> [UInt8] {
        switch color {
        case .black: return [23, 23, 23, 255]
        case .brown: return [105, 54, 26, 255]
        case .red: return [210, 35, 38, 255]
        case .orange: return [244, 112, 18, 255]
        case .yellow: return [245, 210, 39, 255]
        case .violet: return [140, 61, 182, 255]
        case .gold: return [199, 154, 50, 255]
        default: fatalError("Test pigment missing")
        }
    }

    /// Top-down, opaque RGBA. Draw each image independently of the detector.
    private static func fixture(_ colors: [BandColor], degrees: Double = 0,
                                lower: [BandColor]? = nil, thin: Bool = false) -> CGImage {
        let side = 280
        let angle = degrees * .pi / 180
        let dx = cos(angle), dy = sin(angle)
        let backdrop: [UInt8] = [250, 250, 250, 255]
        let ceramic: [UInt8] = [135, 171, 198, 255]
        func pixel(_ x: Double, _ y: Double, _ bands: [BandColor]) -> [UInt8] {
            guard abs(x) < 112, abs(y) <= (thin ? 1 : 25) else { return backdrop }
            let positions: [Double]
            switch bands.count {
            case 6: positions = [-84, -56, -28, 0, 50, 84]
            case 5: positions = [-84, -48, -12, 24, 84]
            case 7: positions = [-84, -56, -28, 0, 28, 56, 84]
            default: positions = [-84, -36, 12, 84]
            }
            for i in bands.indices where abs(x - positions[i]) <= 5 {
                return pigment(bands[i])
            }
            return ceramic
        }
        var rgba: [UInt8] = []
        for row in 0..<side {
            for column in 0..<side {
                let x = Double(column) - 140, y = Double(row) - 140
                let u = x * dx + y * dy
                let v = y * dx - x * dy
                if let lower {
                    rgba += v < 0 ? pixel(u, v + 40, colors) : pixel(u, v - 40, lower)
                } else {
                    rgba += pixel(u, v, colors)
                }
            }
        }
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                           CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func main() {
        func scored(_ last: Int) -> HoverReading? {
            HoverReading(bands: zip(four, [60, 60, 60, last]).map {
                BandEstimate(color: $0, confidencePercent: $1)
            })
        }
        precondition(scored(59) == nil && scored(60) == nil)
        precondition(scored(61)?.confidence == 60.25)
        precondition(HoverReading(bands: Array(repeating: BandEstimate(color: .gold, confidencePercent: 95),
                                              count: 4)) == nil)
        print("PASS strict hover cutoff and invalid codes")

        let left = CGPoint(x: 28, y: 140)
        func matches(_ image: CGImage, _ sensitivity: Int = 1, at cursor: CGPoint,
                     radius: Int = 250, threshold: Int = 60) -> [RadarMatch] {
            HoverDetector.matches(image: image, cursor: cursor, sensitivity: sensitivity,
                                  radius: radius, threshold: threshold)
        }
        func scan(_ image: CGImage, _ sensitivity: Int = 1, at cursor: CGPoint? = nil) -> HoverReading? {
            matches(image, sensitivity, at: cursor ?? left).first?.result
        }
        let ceramic = RGB(r: 122, g: 155, b: 180)
        func shaded(_ pigment: RGB) -> BandColor? {
            ColorBandDetector.estimate(strip: Array(repeating: pigment, count: 8),
                                       body: ceramic, normalizedWidth: 22)?.color
        }
        precondition(shaded(RGB(r: 185, g: 174, b: 50)) == .yellow)
        precondition(shaded(RGB(r: 182, g: 102, b: 43)) == .orange)
        precondition(shaded(RGB(r: 170, g: 130, b: 46)) == .gold)
        precondition(shaded(ceramic) == nil)
        print("PASS shaded yellow, orange and gold separation")

        let horizontal = fixture(four)
        for level in 0...2 {
            precondition(scan(horizontal, level)?.reading.ohms == 4_700)
        }
        precondition(scan(fixture(Array(four.reversed())))?.colors == four)
        precondition(scan(fixture(five, degrees: 90), at: CGPoint(x: 140, y: 28))?.reading.ohms == 10_000)
        let angled = scan(fixture(six, degrees: 30), at: CGPoint(x: 43, y: 84))
        precondition(angled?.reading.ohms == 470_000 && angled?.reading.ppmPerKelvin == 50)
        print("PASS 4/5/6 bands, all sensitivities, reverse, vertical and diagonal")

        precondition(scan(fixture([])) == nil)
        precondition(scan(fixture(Array(four.prefix(3)))) == nil)
        precondition(scan(fixture(six + [.brown])) == nil)
        precondition(scan(fixture(four, thin: true)) == nil)
        precondition(scan(horizontal, at: CGPoint(x: 5, y: 5)) == nil)
        print("PASS blank, incomplete, excess, thin and distant patterns stay hidden")

        let hits = matches(horizontal, at: left)
        precondition(hits.count == 1 && hits[0].result.colors == four, "Duplicate angular probes")
        let hit = hits[0]
        precondition(abs(hit.length - 224) < 3 && abs(hit.halfWidth - 27) < 4, "Barrel geometry")
        precondition(scan(horizontal, at: CGPoint(x: 252, y: 140))?.colors == four, "Reverse endpoint")
        precondition(matches(horizontal, at: center).isEmpty, "Center is not an endpoint")
        precondition(matches(horizontal, at: left, radius: 150).isEmpty, "Outside search radius")
        precondition(matches(horizontal, at: left, threshold: 100).isEmpty, "Configurable threshold")
        let arrival = hit.arrival(speed: 30)
        precondition(arrival >= hit.length / 30 && arrival <= hit.length / 30 + 0.025)
        let display = CGRect(x: -1280, y: -80, width: 1280, height: 800)
        for x: CGFloat in [-1279, -640, -1] {
            for y: CGFloat in [-79, 320, 719] {
                let p = CGPoint(x: x, y: y)
                for degrees in stride(from: 0, to: 360, by: 15) {
                    let sample = RadarMatch(result: hit.result, angle: Double(degrees) * .pi / 180,
                                            length: 224, halfWidth: 27, rank: 1)
                    let frame = sample.placement(at: p, size: CGSize(width: 300, height: 160), in: display)!
                    precondition(display.contains(frame))
                    precondition(!sample.protectedArea(at: p).insetBy(dx: 1, dy: 1).intersects(frame))
                }
            }
        }
        print("PASS endpoint-only radar, radius, deduplication, timing, geometry, 216 card positions")
        let double = fixture(four, lower: five)
        precondition(matches(double, at: left).isEmpty, "Ignore parallel resistors off the cursor axis")
        precondition(scan(double, at: CGPoint(x: 28, y: 100))?.colors == four)
        let crop = CapturedResistorCrop(image: double, scanStartX: 0.2, scanEndX: 0.8)
        let upper = ScanLine(start: CGPoint(x: 56, y: 100), end: CGPoint(x: 224, y: 100))
        let lower = ScanLine(start: CGPoint(x: 56, y: 180), end: CGPoint(x: 224, y: 180))
        precondition(crop.detect(upper).bands.map(\.color) == four)
        precondition(crop.detect(lower).bands.map(\.color) == five)
        precondition(crop.detect(lower.reversed).bands.map(\.color) == Array(five.reversed()))
        precondition(crop.detect(ScanLine(start: .zero, end: CGPoint(x: 10, y: 0))).bands.isEmpty)
        let screen = CGRect(x: -140, y: 50, width: 140, height: 140)
        let rotated = ResistorCrop.make(image: double, screenFrame: screen,
                                         from: CGPoint(x: -112, y: 140), to: CGPoint(x: -28, y: 140))!
        precondition(rotated.detect(rotated.originalLine).bands.map(\.color) == four)
        print("PASS editable endpoints, reversed pixels, short lines and nonzero Retina screen origin")
    }
}
