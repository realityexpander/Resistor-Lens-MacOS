import AppKit
import SwiftUI

@MainActor
enum ManualRegionTests {
    // Slanted bands crossing an off-center scan, plus edge paint, deep
    // shadow, a horizontal glare streak and isolated white pixels.
    private static func fixture() -> CGImage {
        let w = 300, h = 120
        let centers = [30, 95, 160, 270]
        let paint: [[UInt8]] = [[105,54,26], [23,23,23], [210,35,38], [199,154,50]]
        var bytes: [UInt8] = []
        for y in 0..<h {
            let shift = Int((Double(y - 60) * 0.09).rounded())
            for x in 0..<w {
                var c: [UInt8] = [245,245,245]
                if (20...100).contains(y) {
                    c = [135,171,198]
                    if let i = centers.firstIndex(where: { abs(x - $0 - shift) <= 8 }) {
                        c = paint[i]
                        if y < 26 { c = [35,30,28] }
                        if (55...61).contains(y) || (x + 5 * y) % 41 == 0 { c = [250,250,250] }
                    }
                }
                bytes.append(contentsOf: c)
                bytes.append(255)
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: 4 * w, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func run(settings: AppSettings) {
        let image = fixture()
        let pixels = ImagePixels(image: image)!
        let expected: [BandColor] = [.brown, .black, .red, .gold]
        let a = CGPoint(x: 30, y: 70), b = CGPoint(x: 270, y: 70)
        // Deliberately wrong line sample. Verify the 2D pass can change a
        // reading, not just annotate a code that was already correct.
        let seeds = zip([0,65,130,240], [BandColor.brown,.black,.black,.gold]).map { x, color in
            let lo = max(0, Double(x - 8) / 240)
            let hi = min(1, Double(x + 8) / 240)
            return BandEstimate(color: color, confidencePercent: 60,
                                sample: RGB(r: 23, g: 23, b: 23), fraction: lo...hi)
        }
        let pass = ManualBandRegions(pixels: pixels, start: a, end: b, bands: seeds)!
        let bands = pass.refine(seeds)
        precondition(bands.map(\.color) == expected, "2D color recovery")
        guard let stripe = bands[2].region else { fatalError("Missing region") }
        precondition(stripe.sampleCount > 150 && bands[2].sample?.hex == "#D22326")
        precondition(stripe.contains(CGPoint(x: 158, y: 35)) && stripe.contains(CGPoint(x: 163, y: 90)))
        precondition(!stripe.contains(CGPoint(x: 160, y: 13)) && !stripe.contains(CGPoint(x: 140, y: 60)))
        precondition(stripe.outline.last!.y < 25 && stripe.outline.map(\.y).max()! > 96)
        precondition(stripe.outline.first!.x + 3 < stripe.outline[stripe.outline.count / 2 - 1].x)
        precondition(ManualBandRegions(pixels: pixels, start: a, end: CGPoint(x: 45, y: 70), bands: seeds) == nil)

        let capture = CapturedResistorCrop(image: image, scanStartX: 0.1, scanEndX: 0.9)
        let line = ScanLine(start: a, end: b)
        let scan = capture.detect(line)
        print("Manual area scan", scan.bands.map { "\($0.color.rawValue) \($0.region?.sampleCount ?? 0)" })
        precondition(scan.bands.map(\.color) == expected && scan.bands.allSatisfy { $0.region != nil })
        let opposite = capture.detect(line.reversed)
        precondition(opposite.bands.map(\.color) == Array(expected.reversed()))
        let state = ResultState(detection: scan, crop: capture, speechSettings: settings)
        state.remeasure(line)
        let before = state.entries[2].region!.outline
        state.reverse()
        precondition(state.entries[1].region?.outline == before && state.entries[1].sample?.hex == "#D22326")
        state.setColor(.orange, at: 1)
        precondition(state.entries[1].region?.outline == before)
        print("PASS manual masks, slanted edges, glare, shadows, outlier rejection, color recovery and flip")

        // Verify actual outline pixels at different zoom/pan settings.
        for zoom: CGFloat in [1, 2] {
            let size = CGSize(width: 360, height: 150)
            let map = MagnifierTransform(imageSize: capture.pixelSize, viewport: size,
                                         zoom: zoom, pan: CGSize(width: 17, height: -6))
            let overlay = BandDetectionOverlay(entries: Array(state.entries.prefix(4)), direction: .backward,
                                               line: state.scanLine, map: map, handles: [])
            let renderer = ImageRenderer(content: overlay.frame(width: size.width, height: size.height))
            renderer.scale = 2
            let art = ImagePixels(image: renderer.cgImage!)!
            let edge = map.position(before[before.count / 4])
            let x = Int(edge.x * 2), y = Int(edge.y * 2)
            precondition((x-3...x+3).contains { art.bytes[4 * (y * art.width + $0) + 3] > 100 },
                         "Outline must follow the source pixel")
        }
        precondition(capture.sample(at: CGPoint(x: 160, y: 70))?.hex == "#D22326")
        print("PASS rendered manual detection overlays at 1x and 2x, pan and original source RGB")
    }
}
