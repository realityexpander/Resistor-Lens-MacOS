import CoreGraphics
import Foundation

struct HoverReading {
    let reading: ResistorReading
    let colors: [BandColor]
    let confidence: Double
    let weakestBand: Int

    /// Compare the unrounded mean. Equality never qualifies.
    init?(bands: [BandEstimate], threshold: Int = 60) {
        guard let result = ResistorDecoder.decode(bands.map(\.color)) else { return nil }
        let scores = bands.map(\.confidencePercent)
        let mean = Double(scores.reduce(0, +)) / Double(scores.count)
        guard mean > Double(threshold) else { return nil }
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

    /// Include the true pointer and eight evenly spaced boundary samples.
    /// Stratified random samples cover the interior without moving the cursor.
    static func offsets(jitter: Int) -> [CGPoint] {
        let limit = Double(min(15, max(0, jitter)))
        guard limit > 0 else { return [.zero] }
        var points: [CGPoint] = [.zero]
        for i in 0..<8 {
            let a = Double(i) * .pi / 4
            points.append(CGPoint(x: (cos(a) * limit).rounded(.towardZero),
                                  y: (sin(a) * limit).rounded(.towardZero)))
            let b = a + Double.random(in: 0..<(Double.pi / 4))
            let r = limit * sqrt(Double.random(in: 0..<1))
            points.append(CGPoint(x: cos(b) * r, y: sin(b) * r))
        }
        return points
    }

    /// Reuse one screen capture and one pixel buffer for the entire search.
    static func matches(image: CGImage, cursor: CGPoint, sensitivity: Int,
                        radius: Int, threshold: Int, jitter: Int = 0) -> [RadarMatch] {
        guard let pixels = ImagePixels(image: image) else { return [] }
        let level = min(2, max(0, sensitivity))
        let contrast = [56.0, 42.0, 30.0][level]
        var hits: [RadarMatch] = []
        for offset in offsets(jitter: jitter) {
            if Task.isCancelled { return [] }
            let origin = CGPoint(x: cursor.x + offset.x, y: cursor.y + offset.y)
            guard origin.x >= 0, origin.y >= 0, origin.x < CGFloat(pixels.width),
                  origin.y < CGFloat(pixels.height) else { continue }
            scan(pixels, origin: origin, offset: offset, level: level, contrast: contrast,
                 radius: radius, threshold: threshold, hits: &hits)
        }
        // Adjacent rays can cross the same barrel. Collapse them by location,
        // never by decoded resistance (two components can have the same value).
        var distinct: [RadarMatch] = []
        for hit in hits.sorted(by: { $0.fit > $1.fit }) {
            if !distinct.contains(where: { $0.overlaps(hit) }) { distinct.append(hit) }
        }
        return distinct
    }

    private static func scan(_ pixels: ImagePixels, origin: CGPoint, offset: CGPoint,
                             level: Int, contrast: Double, radius: Int, threshold: Int,
                             hits: inout [RadarMatch]) {
        // The opposite edge can be farther from a shifted probe. The accepted
        // endpoint is still constrained by the original pointer-centered disk.
        let reach = radius + Int(ceil(hypot(offset.x, offset.y)))
        for degrees in stride(from: 0, to: 360, by: [3, 2, 1][level]) {
            if Task.isCancelled { return }
            let angle = Double(degrees) * .pi / 180
            let probe = Probe(pixels: pixels, cursor: origin, angle: angle, radius: reach)
            guard probe.samples.count >= 32 else { continue }
            for body in bodyColors(in: probe.samples) {
                let stripes = findStripes(in: probe.samples, body: body, contrast: contrast)
                guard stripes.count >= 4 else { continue }
                for first in 0...(stripes.count - 4) {
                    for count in 4...min(6, stripes.count - first) {
                        let before = first > 0 ? stripes[first - 1] : nil
                        let after = first + count < stripes.count ? stripes[first + count] : nil
                        if var hit = assess(Array(stripes[first..<(first + count)]),
                                            before: before, after: after, probe: probe,
                                            body: body, contrast: contrast, angle: angle,
                                            radius: reach, threshold: threshold) {
                            hit.offset = offset
                            guard hit.distance <= Double(radius) else { continue }
                            hits.append(hit)
                        }
                    }
                }
            }
        }
    }

    /// Ray from the lead. A short margin behind the tip lets the user
    /// land directly on the first stripe. Never translate the ray sideways.
    private struct Probe {
        let samples: [RGB]
        let cursorIndex: Int
        let pixels: ImagePixels
        let start: CGPoint
        let dx: Double
        let dy: Double

        init(pixels: ImagePixels, cursor: CGPoint, angle: Double, radius: Int) {
            self.pixels = pixels
            let xStep = cos(angle), yStep = sin(angle)
            dx = xStep
            dy = yStep
            let origin = cursor
            var row: [RGB] = []
            var first = 0
            for i in -min(60, radius / 3)...(radius + 18) {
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
                               probe: Probe, body: RGB, contrast: Double, angle: Double,
                               radius: Int, threshold: Int) -> RadarMatch? {
        let first = stripes[0].center
        let last = stripes[stripes.count - 1].center
        let span = Double(last - first)
        let near = Double(first - probe.cursorIndex)
        let far = Double(last - probe.cursorIndex)
        guard span >= 23, near >= -max(3, span * 0.06), near <= span * 0.43,
              far <= Double(radius) else { return nil }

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
        var halfWidths: [Double] = []
        var errors: [Double] = []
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
            // Estimate both sidewalls from pigment continuity. Prefer a ray
            // that bisects every band over a chord through one side of the part.
            func extent(_ sign: Double) -> Double {
                var d = crossDistance
                while d < span * 0.48, let other = probe.neighbor(at: stripe.center, across: sign * (d + 1)),
                      other.difference(center) < 92, other.difference(body) > contrast * 0.65 {
                    d += 1
                }
                return d
            }
            let plus = extent(1), minus = extent(-1)
            halfWidths.append((plus + minus) / 2)
            errors.append(abs(plus - minus) / (plus + minus))
            let size = Int((360 * Double(stripe.width) / span).rounded())
            guard let band = ColorBandDetector.estimate(strip: core, body: body,
                                                       normalizedWidth: size) else { return nil }
            bands.append(band)
        }
        guard Set(bands.map(\.color)).count > 1 else { return nil }

        // A single wide outlier often consists of two bands merged by glare.
        // Two wider end bands are common on real resistors and are fine.
        let outlier = Double(widths[widths.count - 1] - widths[widths.count - 2]) / median
        let error = errors.reduce(0, +) / Double(errors.count)
        guard error < 0.38, let width = halfWidths.max() else { return nil }
        // Follow the end cap until its pigment changes to lead/background.
        let edge = stripes.last!.range.upperBound
        let stop = min(probe.samples.count, edge + max(4, Int(span * 0.4)))
        var end = edge
        while end < stop && probe.samples[end].difference(body) < contrast * 1.25 { end += 1 }
        let length = Double(end - probe.cursorIndex)
        guard length <= Double(radius) else { return nil }
        // Only inspect the surfaces of geometrically verified hits. Keep
        // the original ray, bounds, confidence gate and reading order.
        if bands.contains(where: { [.yellow, .gold, .white, .silver, .gray].contains($0.color) }) {
            let lo = stripes[0].range.lowerBound
            let hi = stripes[stripes.count - 1].range.upperBound - 1
            func at(_ i: Int) -> CGPoint {
                CGPoint(x: probe.start.x + Double(i) * probe.dx, y: probe.start.y + Double(i) * probe.dy)
            }
            if let surface = BandSurface(pixels: probe.pixels, start: at(lo), end: at(hi),
                                         hoverRadius: (halfWidths.min() ?? 0) * 0.84) {
                let scale = Double(hi - lo)
                for i in bands.indices {
                    let stripe = stripes[i].range
                    let lower = Double(stripe.lowerBound - lo) / scale
                    let upper = Double(stripe.upperBound - 1 - lo) / scale
                    bands[i].fraction = lower...upper
                }
                bands = surface.refine(bands, lockGeometry: true)
            }
        }
        // If both directions decode, prefer the wider gap before the tolerance band.
        let toleranceGap = stripes.count == 4 ? 2 : 3
        let otherGap = spacing.count - 1 - toleranceGap
        if spacing[otherGap] > spacing[toleranceGap] { bands.reverse() }
        guard let reading = HoverReading(bands: bands, threshold: threshold) ?? HoverReading(bands: Array(bands.reversed()), threshold: threshold) else {
            return nil
        }
        let rank = reading.confidence + 10 * Double(stripes.count) - 5 * outlier - 45 * error
        return RadarMatch(result: reading, angle: angle, length: length,
                          halfWidth: max(width + 2, span * 0.14), rank: rank)
    }
}

struct RadarMatch {
    let result: HoverReading
    let angle: Double  // clockwise from the positive x axis in image space
    let length: Double
    let halfWidth: Double
    let rank: Double
    var offset: CGPoint = .zero

    // Prefer a well-centered scan. Break near ties in favor of the actual tip.
    var fit: Double { rank - 0.18 * hypot(offset.x, offset.y) }
    var distance: Double {
        hypot(offset.x + cos(angle) * length, offset.y + sin(angle) * length)
    }

    func overlaps(_ other: RadarMatch) -> Bool {
        let delta = abs(atan2(sin(angle - other.angle), cos(angle - other.angle)))
        guard delta < 0.55 else { return false }
        // Compare the physical midpoints along the normal to the mean axis.
        let normal = angle + atan2(sin(other.angle - angle), cos(other.angle - angle)) / 2
        func lateral(_ m: RadarMatch) -> Double {
            let x = m.offset.x + cos(m.angle) * m.length / 2
            let y = m.offset.y + sin(m.angle) * m.length / 2
            return y * cos(normal) - x * sin(normal)
        }
        return abs(lateral(self) - lateral(other)) < (halfWidth + other.halfWidth) * 0.8
    }

    /// First time a clockwise turn starting at twelve can reach this end.
    func arrival(speed: Double) -> Double {
        let phase = (angle / (2 * .pi) + 0.25).truncatingRemainder(dividingBy: 1)
        return (ceil(distance * 40 / speed - phase) + phase) / 40
    }

    /// AppKit uses a bottom-left origin. Protect the full rotated body plus
    /// both endpoint markers and the cursor tail when placing the card.
    func protectedArea(at p: CGPoint) -> CGRect {
        let u = cos(angle), v = -sin(angle)
        let w = halfWidth + 8
        var area = CGRect(x: p.x - 39, y: p.y - 39, width: 78, height: 78)
        for d in [-6.0, length + 9] {
            for side in [-w, w] {
                let x = p.x + offset.x + u * d - v * side
                let y = p.y - offset.y + v * d + u * side
                area = area.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return area.insetBy(dx: -6, dy: -6)
    }

    func placement(at point: CGPoint, size: CGSize, in bounds: CGRect) -> CGRect? {
        let keep = protectedArea(at: point)
        let x = min(max(point.x + 12, bounds.minX), bounds.maxX - size.width)
        let y = min(max(point.y - size.height / 2, bounds.minY), bounds.maxY - size.height)
        let options = [CGPoint(x: x, y: keep.minY - size.height), CGPoint(x: x, y: keep.maxY),
                       CGPoint(x: keep.maxX, y: y), CGPoint(x: keep.minX - size.width, y: y)]
        return options.map { CGRect(origin: $0, size: size) }
            .filter { bounds.contains($0) && !$0.intersects(keep.insetBy(dx: 1, dy: 1)) }
            .min { hypot($0.midX - point.x, $0.midY - point.y) < hypot($1.midX - point.x, $1.midY - point.y) }
    }
}
