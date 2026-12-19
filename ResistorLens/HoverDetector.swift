import CoreGraphics
import Foundation

struct HoverReading {
    let reading: ResistorReading
    let colors: [BandColor]
    let confidence: Double
    let weakestBand: Int

    /// Compare the unrounded mean. A score of exactly 60 must stay hidden.
    init?(bands: [BandEstimate]) {
        guard let result = ResistorDecoder.decode(bands.map(\.color)) else { return nil }
        let scores = bands.map(\.confidencePercent)
        let mean = Double(scores.reduce(0, +)) / Double(scores.count)
        guard mean > 60 else { return nil }
        reading = result
        colors = bands.map(\.color)
        confidence = mean
        weakestBand = scores.min() ?? 0
    }
}

private extension RGB {
    func difference(_ other: RGB) -> Double {
        max(abs(r - other.r), abs(g - other.g), abs(b - other.b))
    }
}

/// Search for repeated strips of pigment on one continuous body. A plausible
/// sequence must also extend across the resistor on two parallel scan lines.
enum HoverDetector {
    private struct Stripe {
        let range: Range<Int>
        var center: Int { range.lowerBound + range.count / 2 }
        var width: Int { range.count }
    }

    private struct Candidate {
        let result: HoverReading
        let rank: Double
    }

    static func detect(image: CGImage, cursor: CGPoint, sensitivity: Int) -> HoverReading? {
        guard let pixels = ImagePixels(image: image) else { return nil }
        let level = min(2, max(0, sensitivity))
        let contrast = [56.0, 42.0, 30.0][level]
        let step = [30, 15, 10][level]
        let offsets: [Double] = [
            [0.0, -7, 7],
            [0.0, -7, 7, -15, 15, -24, 24],
            [0.0, -7, 7, -15, 15, -24, 24, -32, 32]
        ][level]
        var best: Candidate?
        for degrees in stride(from: 0, to: 180, by: step) {
            let angle = Double(degrees) * .pi / 180
            for offset in offsets {
                if Task.isCancelled { return nil }
                let probe = Probe(pixels: pixels, cursor: cursor, angle: angle, offset: offset)
                guard probe.samples.count >= 32 else { continue }
                for body in bodyColors(in: probe.samples) {
                    let stripes = findStripes(in: probe.samples, body: body, contrast: contrast)
                    guard stripes.count >= 4 else { continue }
                    for first in 0...(stripes.count - 4) {
                        for count in 4...min(6, stripes.count - first) {
                            let group = Array(stripes[first..<(first + count)])
                            let before = first > 0 ? stripes[first - 1] : nil
                            let after = first + count < stripes.count ? stripes[first + count] : nil
                            if let candidate = assess(group, before: before, after: after,
                                                      probe: probe, body: body,
                                                      contrast: contrast, offset: offset),
                               candidate.rank > (best?.rank ?? 0) {
                                best = candidate
                            }
                        }
                    }
                }
            }
        }
        return best?.result
    }

    /// One-pixel steps along an angled diameter through the search area.
    private struct Probe {
        let samples: [RGB]
        let cursorIndex: Int
        let pixels: ImagePixels
        let start: CGPoint
        let dx: Double
        let dy: Double

        init(pixels: ImagePixels, cursor: CGPoint, angle: Double, offset: Double) {
            self.pixels = pixels
            let xStep = cos(angle), yStep = sin(angle)
            dx = xStep
            dy = yStep
            let origin = CGPoint(x: cursor.x - offset * yStep, y: cursor.y + offset * xStep)
            let radius = max(pixels.width, pixels.height)
            var row: [RGB] = []
            var first = 0
            for i in -radius...radius {
                let x = Int((origin.x + Double(i) * xStep).rounded())
                let y = Int((origin.y + Double(i) * yStep).rounded())
                guard (0..<pixels.width).contains(x), (0..<pixels.height).contains(y) else { continue }
                if row.isEmpty { first = i }
                row.append(pixels.color(x: x, y: y))
            }
            samples = row
            cursorIndex = -first
            start = CGPoint(x: origin.x + Double(first) * xStep, y: origin.y + Double(first) * yStep)
        }

        func neighbor(at index: Int, across distance: Double) -> RGB? {
            let x = Int((start.x + Double(index) * dx - distance * dy).rounded())
            let y = Int((start.y + Double(index) * dy + distance * dx).rounded())
            guard (0..<pixels.width).contains(x), (0..<pixels.height).contains(y) else { return nil }
            return pixels.color(x: x, y: y)
        }
    }

    private static func bodyColors(in row: [RGB]) -> [RGB] {
        // A few common, flat colors are enough to cover a backdrop and the barrel.
        var bins: [Int: (RGB, Int)] = [:]
        for i in stride(from: 1, to: row.count - 1, by: 2) {
            let c = row[i]
            guard c.difference(row[i - 1]) < 20, c.difference(row[i + 1]) < 20 else { continue }
            let key = (Int(c.r) / 24) * 144 + (Int(c.g) / 24) * 12 + Int(c.b) / 24
            let previous = bins[key] ?? (c, 0)
            bins[key] = (previous.0, previous.1 + 1)
        }
        return bins.keys.sorted {
            let a = bins[$0]!.1, b = bins[$1]!.1
            return a == b ? $0 < $1 : a > b
        }.prefix(5).compactMap { bins[$0]?.0 }
    }

    private static func findStripes(in row: [RGB], body: RGB, contrast: Double) -> [Stripe] {
        var stripes: [Stripe] = []
        var begin: Int?
        // Demand two adjacent body samples on both sides. This also absorbs
        // isolated highlights inside a band without joining separate bands.
        for i in 1..<row.count where row[i].difference(body) < contrast &&
                                         row[i - 1].difference(body) < contrast {
            if let begin, i - 1 - begin >= 2 {
                stripes.append(Stripe(range: begin..<(i - 1)))
            }
            begin = i + 1
        }
        return stripes
    }

    private static func assess(_ stripes: [Stripe], before: Stripe?, after: Stripe?,
                               probe: Probe, body: RGB, contrast: Double, offset: Double) -> Candidate? {
        let first = stripes[0].center
        let last = stripes[stripes.count - 1].center
        let span = Double(last - first)
        let middle = Double(first + last) / 2
        let displacement = abs(Double(probe.cursorIndex) - middle)
        guard span >= 23, displacement <= span * 0.76, abs(offset) <= span * 0.33 else { return nil }

        let widths = stripes.map(\.width).sorted()
        let median = Double(widths[widths.count / 2])
        guard Double(widths[0]) >= median * 0.40,
              Double(widths.last!) <= median * 2.6,
              median >= span * 0.022, median <= span * 0.22 else { return nil }
        let spacing = zip(stripes, stripes.dropFirst()).map { Double($1.center - $0.center) }
        guard let smallest = spacing.min(), let largest = spacing.max(),
              smallest >= median * 1.08, largest <= smallest * 3.5 else { return nil }

        let crossDistance = max(2, span * 0.093)
        // Do not silently shorten a longer code just because its middle
        // four colors happen to form a legal resistor value.
        for neighbor in [before, after].compactMap({ $0 }) {
            let gap = Double(min(abs(first - neighbor.center), abs(last - neighbor.center)))
            guard gap <= smallest * 3.5, Double(neighbor.width) >= median * 0.45,
                  Double(neighbor.width) <= median * 2.6 else { continue }
            let center = probe.samples[neighbor.center]
            if [-crossDistance, crossDistance].contains(where: { distance in
                guard let nearby = probe.neighbor(at: neighbor.center, across: distance) else { return false }
                return nearby.difference(center) < 65 && nearby.difference(body) > contrast * 0.75
            }) { return nil }
        }
        var bands: [BandEstimate] = []
        for stripe in stripes {
            let inset = stripe.width / 4
            let core = Array(probe.samples[(stripe.range.lowerBound + inset)..<(stripe.range.upperBound - inset)])
            let center = RGB.average(core)
            guard center.difference(body) >= contrast else { return nil }
            // A diagonal that leaves the body early can turn part of a
            // longer pattern into a legal code. Require both flanks on every stripe.
            for distance in [-crossDistance, crossDistance] {
                guard let other = probe.neighbor(at: stripe.center, across: distance),
                      other.difference(center) < 65,
                      other.difference(body) > contrast * 0.75 else { return nil }
            }
            let size = Int((360 * Double(stripe.width) / span).rounded())
            guard let band = ColorBandDetector.estimate(strip: core, body: body,
                                                       normalizedWidth: size) else { return nil }
            bands.append(band)
        }
        guard Set(bands.map(\.color)).count > 1 else { return nil }

        // If both directions decode, prefer the wider gap before the tolerance band.
        let toleranceGap = stripes.count == 4 ? 2 : 3
        let otherGap = spacing.count - 1 - toleranceGap
        if spacing[otherGap] > spacing[toleranceGap] { bands.reverse() }
        guard let reading = HoverReading(bands: bands) ?? HoverReading(bands: Array(bands.reversed())) else {
            return nil
        }
        // A single wide outlier often consists of two bands merged by glare.
        // Two wider end bands are common on real resistors and are fine.
        let outlier = Double(widths[widths.count - 1] - widths[widths.count - 2]) / median
        let rank = reading.confidence + 10 * Double(stripes.count) - 5 * outlier
                 - (displacement + abs(offset)) / span * 8
        return Candidate(result: reading, rank: rank)
    }
}
