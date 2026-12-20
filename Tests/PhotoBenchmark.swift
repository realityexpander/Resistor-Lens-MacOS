import AppKit
import ImageIO

/// Development comparison. Coordinates are marked by hand and held fixed for
/// both binaries. No labels are passed into the scanner. The eight ESP32-CAM
/// readings come from the source project's approved_samples.json (predictions,
/// no meter readings). The apparent gold tolerances are visual annotations.
/// The five-band sequence is from the Ohmnist photographer's filename.
@main
struct PhotoBenchmark {
    static func main() {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases: [(Int, Int, Int, Int, Int, [BandColor])] = [
            (1,143,218,274,191, [.gold, .black, .red, .brown]),
            (2,252,276,386,255, [.gold, .brown, .black, .orange]),
            (3,135,174,270,176, [.green, .brown, .brown, .gold]),
            (4,161,162,294,165, [.gold, .brown, .blue, .green]),
            (5,357,353,491,373, [.violet, .green, .orange, .gold]),
            (6,330,213,455,211, [.gold, .red, .violet, .yellow]),
            (7,449,260,589,299, [.gold, .red, .blue, .green]),
            (8,342,294,476,335, [.violet, .green, .orange, .gold]),
            (9,1090,2350,1687,2335, [.brown, .red, .black, .silver, .brown]),
            // Additional visual checks. Labels read by eye, no source values.
            (10,348,145,680,145, [.green, .blue, .orange, .gold]),
            (11,456,80,634,80, [.gold, .red, .black, .brown]),
            (11,387,283,665,283, [.brown, .black, .red, .gold]),
            (11,266,534,791,534, [.brown, .black, .red, .gold]),
            (12,58,72,232,72, [.brown, .black, .black, .gold])
        ]
        var exact = 0, metal = 0, read = 0, reversed = 0
        for (i, fixture) in cases.enumerated() {
            let (photo, x1, y1, x2, y2, expected) = fixture
            let file = folder.appendingPathComponent("\(photo).jpg")
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let pixels = ImagePixels(image: image) else {
                print("Photo \(i+1) unavailable")
                continue
            }
            let a = CGPoint(x: x1, y: y1), b = CGPoint(x: x2, y: y2)
            let result = ColorBandDetector.detect(pixels: pixels, pixelStart: a, pixelEnd: b)
            let colors = result.bands.map(\.color)
            let reverse = ColorBandDetector.detect(pixels: pixels, pixelStart: b, pixelEnd: a)
            if reverse.bands.map(\.color) == Array(expected.reversed()) { reversed += 1 }
            if colors == expected { exact += 1 }
            let index = expected.firstIndex(where: { $0 == .silver || $0 == .gold })!
            if colors.count == expected.count && colors[index] == expected[index] { metal += 1 }
            read += 1
            let details = result.bands.map { "\($0.color.rawValue) \($0.sample?.hex ?? "-")" }
            print("Photo \(i+1) \(colors == expected ? "matched" : "review") \(details)")
        }
        print("Photo comparison \(CommandLine.arguments[2]) (development set): \(read)/\(cases.count) loaded, full labels \(exact)/\(read), reversed \(reversed)/\(read), count + metal position \(metal)/\(read)")
    }
}
