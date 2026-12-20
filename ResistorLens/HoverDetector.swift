import CoreGraphics
import Foundation

struct HoverReading {
    let reading: ResistorReading
    let colors: [BandColor]
    let confidence: Double
    let weakestBand: Int
    let measuredBands: Int
    let adjustments: Int

    /// Compare the unrounded mean. Equality never qualifies.
    init?(bands: [BandEstimate], threshold: Int = 60) {
        guard (4...6).contains(bands.count) else { return nil }
        let entries = bands.map { BandEntry($0) }[...]
        let direction = BandInterpretation.preferredDirection(entries)
        let fit = BandInterpretation(entries, direction: direction)
        guard let result = fit.reading else { return nil }
        let scores = bands.map(\.confidencePercent)
        let mean = Double(scores.reduce(0, +)) / Double(scores.count)
        guard mean > Double(threshold) else { return nil }
        reading = result
        colors = fit.bands.map(\.color)
        measuredBands = bands.filter { $0.region != nil }.count
        adjustments = fit.adjustments.count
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

    // The inexpensive sweep only locates likely barrels. It never assigns
    // colors, a band count or an electrical value to the final result.
    private struct Proposal {
        let axis: RadarAxis
        let start: CGPoint   // native pixels, at the outer edges of the ink
        let end: CGPoint
        var quality: Double
        var transverse = false
    }

    /// One snapshot per dwell. Radar distances use display coordinates, while
    /// the shared detector sees the original full-resolution screenshot.
    static func matches(image: CGImage, cursor: CGPoint, sensitivity: Int,
                        radius: Int, threshold: Int, jitter: Int = 0,
                        pixelScale: Double = 1) -> [RadarMatch] {
        guard pixelScale.isFinite, pixelScale > 0, let pixels = ImagePixels(image: image) else { return [] }
        let level = min(2, max(0, sensitivity))
        let contrast = [56.0, 42.0, 30.0][level]
        func probe(_ offset: CGPoint, _ angle: Double) -> [Proposal] {
            let origin = CGPoint(x: cursor.x + offset.x, y: cursor.y + offset.y)
            guard origin.x >= 0, origin.y >= 0, origin.x * pixelScale < Double(pixels.width),
                  origin.y * pixelScale < Double(pixels.height) else { return [] }
            let reach = radius + Int(ceil(hypot(offset.x, offset.y)))
            let ray = Probe(pixels: pixels, cursor: origin, angle: angle, radius: reach, scale: pixelScale)
            var found = locate(ray, angle: angle, offset: offset, contrast: contrast, reach: reach)
                .filter { $0.axis.distance <= Double(radius) }
            if offset == .zero, let extra = transverse(ray, angle: angle, level: level, radius: radius) {
                found.append(extra)
            }
            return found
        }
        var proposals: [Proposal] = []
        for offset in offsets(jitter: jitter) {
            for degrees in stride(from: 0, to: 360, by: [3, 2, 1][level]) {
                if Task.isCancelled { return [] }
                proposals += probe(offset, Double(degrees) * .pi / 180)
            }
        }

        // Reject partial chords before they can start the look-ahead
        // timer. Use geometry only here, never a future decoded value.
        // The middle of an arc of supported directions is more likely to
        // pass through the full barrel than its brightest outer edge.
        let profiles = proposals.filter { $0.transverse }
        let direct = proposals.filter { !$0.transverse && $0.axis.offset == .zero && $0.quality > -3.5 }
        proposals = proposals.compactMap { original in
            var p = original
            let axis = p.axis
            if direct.contains(where: { axis.overlaps($0.axis) && axis.distance < 0.83 * $0.axis.distance }) {
                return nil
            }
            let nearby = profiles.filter { axis.overlaps($0.axis) }
            guard nearby.count >= 3 else { return p }
            let spans = nearby.map { $0.axis.distance }.sorted()
            let median = spans[spans.count / 2]
            if axis.distance < 0.81 * median { return nil }
            let angles = nearby.map { q -> Double in
                let a = q.axis.angle - axis.angle
                return atan2(sin(a), cos(a))
            }.sorted()
            let deviation = abs(angles[angles.count / 2])
            if p.transverse {
                p.quality -= 66 * deviation + 20 * abs(1 - axis.distance / median)
            }
            return p
        }
        // Do not run a full 2D fit on thousands of rays, or count the same
        // pixels multiple times when body estimates or jitter offsets coincide.
        var groups: [[Proposal]] = []
        // Jitter is a recovery pass. Give the true pointer its full set of
        // independent verification lines even when many offsets are enabled.
        let ordered = proposals.sorted {
            let a = $0.axis.offset == .zero, b = $1.axis.offset == .zero
            return a != b ? a : $0.quality > $1.quality
        }
        for proposal in ordered {
            if Task.isCancelled { return [] }
            if let i = groups.firstIndex(where: {
                ($0[0].axis.offset == .zero) == (proposal.axis.offset == .zero) && $0[0].axis.overlaps(proposal.axis)
            }) {
                if groups[i].count < 5 && !groups[i].contains(where: { $0.axis.sameLine(as: proposal.axis) }) {
                    groups[i].append(proposal)
                }
            } else if groups.count < 8 {
                groups.append([proposal])
            }
        }
        var hits: [RadarMatch] = []
        for var group in groups {
            let seed = group[0].axis
            if seed.offset != .zero {
                let centered = hits.filter { $0.offset == .zero && seed.overlaps($0.axis) }
                if centered.contains(where: { hit in
                    centered.contains { !hit.axis.sameLine(as: $0.axis) && hit.result.colors == $0.result.colors }
                }) { continue }
            }
            var measured: [RadarMatch] = []
            // At coarse angular resolution (or zero jitter) a narrow barrel
            // may only intersect one ray. Verify the neighboring rays too.
            if group.count < 3 {
                let step = atan2(2.5, seed.length)
                for angle in [seed.angle - step, seed.angle + step] {
                    if Task.isCancelled { return [] }
                    let nearby = probe(seed.offset, angle).filter {
                        seed.overlaps($0.axis) && abs($0.axis.distance - seed.distance) < seed.distance * 0.16
                    }
                    if let extra = nearby.max(by: { $0.quality < $1.quality }),
                       !group.contains(where: { $0.axis.sameLine(as: extra.axis) }) {
                        group.append(extra)
                    }
                }
            }
            for candidate in group {
                if Task.isCancelled { return [] }
                let detection = ColorBandDetector.detect(pixels: pixels, pixelStart: candidate.start,
                                                         pixelEnd: candidate.end)
                let bands = detection.bands
                guard let first = bands.first?.fraction, let last = bands.last?.fraction,
                      first.lowerBound < 0.14, last.upperBound > 0.86,
                      Set(bands.map(\.color)).count > 1,
                      let reading = HoverReading(bands: bands, threshold: threshold) else { continue }
                var axis = candidate.axis
                if candidate.transverse {
                    guard let verified = verifyAxis(candidate, bands: bands, cursor: cursor, scale: pixelScale) else { continue }
                    axis = verified
                }
                // Keep reliability separate from the reported confidence.
                let coverage = Double(reading.measuredBands) / Double(bands.count)
                let quality = 0.9 * reading.confidence + 0.1 * Double(reading.weakestBand)
                            + 5 * coverage - 8 * Double(reading.adjustments)
                measured.append(RadarMatch(result: reading, axis: axis, rank: quality + candidate.quality))
            }
            // An off-tip result needs corroboration from another physical
            // line. A stray high-confidence chord cannot trigger a popup.
            if seed.offset == .zero {
                hits += measured
            } else {
                hits += measured.filter { hit in
                    measured.contains {
                        $0.result.colors == hit.result.colors && !hit.axis.sameLine(as: $0.axis) &&
                        max(hit.distance, $0.distance) <= 1.20 * min(hit.distance, $0.distance)
                    }
                }
            }
        }
        guard !Task.isCancelled else { return [] }
        return RadarMatch.schedule(hits, radius: Double(radius))
    }

    private static func locate(_ probe: Probe, angle: Double, offset: CGPoint,
                               contrast: Double, reach: Int) -> [Proposal] {
        guard probe.samples.count >= 32 else { return [] }
        var candidates: [Proposal] = []
        for body in bodyColors(in: probe.samples) {
            let stripes = findStripes(in: probe.samples, body: body, contrast: contrast)
            guard stripes.count >= 4 else { continue }
            for first in 0...(stripes.count - 4) {
                for count in 4...min(6, stripes.count - first) {
                    let before = first > 0 ? stripes[first - 1] : nil
                    let after = first + count < stripes.count ? stripes[first + count] : nil
                    if let candidate = assess(Array(stripes[first..<(first + count)]),
                                              before: before, after: after, probe: probe,
                                              body: body, contrast: contrast, angle: angle,
                                              radius: reach, offset: offset) {
                        candidates.append(candidate)
                    }
                }
            }
        }
        return candidates
    }

    /// A highlight or a pale metallic ring can erase a boundary on a single
    /// ray. Find paired edges on seven parallel profiles, independently of hue.
    /// The response is strongest where the two flanks resemble each other and
    /// the center differs from both. This proposes endpoints, never a color.
    private static func transverse(_ probe: Probe, angle: Double, level: Int, radius: Int) -> Proposal? {
        let count = min(radius + 1, probe.samples.count - probe.cursorIndex)
        guard count >= 40 else { return nil }
        // A coarse profile may merge adjacent rings. Never turn a clear
        // run of more than six stripes into a shorter standard code.
        for body in bodyColors(in: probe.samples) {
            let stripes = findStripes(in: probe.samples, body: body, contrast: [56.0, 42.0, 30.0][level])
            let full = stripes.filter { stripe in
                guard stripe.center >= probe.cursorIndex - 3, stripe.width >= 3 else { return false }
                let center = probe.samples[stripe.center]
                return [-6.0, 6.0].allSatisfy { distance in
                    guard let p = probe.neighbor(at: stripe.center, across: distance) else { return false }
                    return p.difference(center) < 48 && p.difference(body) > 30
                }
            }
            if full.count > 6 { return nil }
        }
        let spread = min(16, max(4, radius / 9))
        let offsets = [-spread, -3 * spread / 4, -spread / 2, 0, spread / 2, 3 * spread / 4, spread]
        let margin = 24
        var rows: [[RGB]] = []
        for offset in offsets {
            var line: [RGB] = []
            line.reserveCapacity(count + 2 * margin)
            let d = Double(offset)
            func pixel(_ j: Int) -> RGB {
                let p = probe.point(j + probe.cursorIndex, across: d)
                return probe.pixels.color(x: Int(p.x.rounded()), y: Int(p.y.rounded()))
            }
            var a = pixel(-margin - 1), b = pixel(-margin)
            for x in -margin..<(count + margin) {
                let c = pixel(x + 1)
                line.append(RGB(r: (a.r + 2*b.r + c.r) / 4, g: (a.g + 2*b.g + c.g) / 4,
                                b: (a.b + 2*b.b + c.b) / 4))
                a = b
                b = c
            }
            rows.append(line)
        }
        let cutoff = [14.0, 9.0, 7.0][level]
        var best: Proposal?
        for width in [5, 9, 13, 18, 24] where count >= width * 5 {
            var response = [Double](repeating: 0, count: count)
            var flanks = response
            var signals = [Double](repeating: 0, count: rows.count)
            for x in 0..<count {
                let j = x + margin
                var votes = 0
                for i in rows.indices {
                    let a = rows[i][j - width], b = rows[i][j], c = rows[i][j + width]
                    let v = min(a.difference(b), b.difference(c)) - 0.55 * a.difference(c)
                    signals[i] = v
                    if v >= cutoff { votes += 1 }
                }
                guard votes >= 4 else { continue }
                flanks[x] = min(max(signals[0], signals[1]), max(signals[5], signals[6]))
                signals.sort()
                response[x] = signals[3]
            }
            let strongest = response.indices.filter { x in
                response[x] >= cutoff && (x == 0 || response[x] > response[x - 1]) &&
                    (x + 1 == count || response[x] >= response[x + 1])
            }.sorted { response[$0] > response[$1] }
            var peaks: [Int] = []
            for x in strongest where !peaks.contains(where: { Double(abs(x - $0)) < Double(width) * 1.55 }) {
                peaks.append(x)
                if peaks.count == 8 { break }
            }
            guard peaks.count >= 3 else { continue }
            peaks.sort()
            for start in 0...min(1, peaks.count - 3) {
                for n in 3...min(6, peaks.count - start) {
                    let indices = Array(peaks[start..<(start + n)])
                    let gaps = zip(indices, indices.dropFirst()).map { $1 - $0 }
                    guard let pitch = gaps.min(), let widest = gaps.max(),
                          Double(pitch) <= 3.8 * Double(width), widest <= 6 * width,
                          Double(widest) <= 3.1 * Double(pitch) else { continue }
                    var first = indices[0], last = indices[n - 1]
                    // Three supported edges can suggest a missing tolerance
                    // ring. Only the complete manual detector can confirm it.
                    if n == 3 {
                        let ratio = Double(first) / Double(pitch)
                        if ratio > 1.2 && ratio < 2.9 && response[first] >= 14 {
                            first = Int(0.6 * Double(width))
                        } else if ratio < 0.65 && Double(widest) < 1.5 * Double(pitch) {
                            last += Int(1.65 * Double(pitch))
                        } else { continue }
                    }
                    let span = last - first
                    guard span >= 28, span <= 18 * width, Double(first) <= 0.36 * Double(span),
                          indices.filter({ response[$0] > 25 }).count >= 2,
                          indices.filter({ flanks[$0] > cutoff }).count >= max(2, n - 2) else { continue }
                    if start > 0 && response[peaks[start - 1]] > 24 &&
                        (first - peaks[start - 1]) * 4 < widest * 7 { continue }
                    if start + n < peaks.count && response[peaks[start + n]] > 24 &&
                        (peaks[start + n] - indices[n - 1]) * 4 < widest * 7 { continue }
                    if n > 3 && n < 6 && widest * 2 > pitch * 3 &&
                        gaps[0] != widest && gaps[n - 2] != widest { continue }
                    let lo = max(0, first - width / 2 - 2)
                    let hi = last + width / 2 + 2
                    guard hi < count else { continue }
                    var score = 0.0
                    for i in indices {
                        let center = min(100, response[i])
                        score += 0.43 * center + 0.57 * min(center, max(0, flanks[i]))
                    }
                    score /= Double(n)
                    score += 2 * Double(min(5, n)) - 5 * max(0, Double(first) / Double(width) - 1)
                    score += 10 * min(1, 2 * Double(width) / Double(pitch))
                    if n == 3 { score -= 12 }
                    if n >= 4 {
                        let i = gaps[0] < gaps[n - 2] ? 0 : n - 3
                        score -= Double(abs(gaps[i] - gaps[i + 1]))
                    }
                    guard score >= [48.0, 36.0, 30.0][level] else { continue }
                    let quality = min(-5, (score - 120) * 0.2)
                    if let best, best.quality >= quality { continue }
                    let length = Double(hi) + min(Double(width), Double(span) * 0.12)
                    guard length <= Double(radius) else { continue }
                    let axis = RadarAxis(angle: angle, length: length, halfWidth: Double(span) * 0.2, offset: .zero)
                    best = Proposal(axis: axis, start: probe.point(probe.cursorIndex + lo),
                                    end: probe.point(probe.cursorIndex + hi), quality: quality, transverse: true)
                }
            }
        }
        return best
    }

    /// A chord exiting through the side of a resistor can resemble a
    /// shorter component. Check the measured 2D paint on both sides of
    /// the proposed axis and use it to size the outline.
    private static func verifyAxis(_ proposal: Proposal, bands: [BandEstimate], cursor: CGPoint, scale: Double) -> RadarAxis? {
        let axis = proposal.axis
        let dx = cos(axis.angle), dy = sin(axis.angle)
        let span = hypot(proposal.end.x - proposal.start.x, proposal.end.y - proposal.start.y) / scale
        var widths: [Double] = []
        var centers: [(along: Double, across: Double)] = []
        for (index, band) in bands.enumerated() {
            guard let region = band.region else { continue }
            var below = 0.0, above = 0.0
            var first = Double.infinity, last = -Double.infinity
            for p in region.outline {
                let u = Double(p.x) / scale - Double(cursor.x + axis.offset.x)
                let v = Double(p.y) / scale - Double(cursor.y + axis.offset.y)
                let x = u * dx + v * dy
                let y = v * dx - u * dy
                first = min(first, x)
                last = max(last, x)
                below = max(below, -y)
                above = max(above, y)
            }
            if first < last {
                centers.append(((first + last) * 0.5, (above - below) * 0.5))
            }
            // A shifted start must come from a configured jitter probe.
            // A steep angle must not silently translate the cursor sideways.
            if index == 0 && abs(below - above) > 0.41 * (below + above) { return nil }
            if index == bands.count - 1 && abs(below - above) > 0.63 * (below + above) { return nil }
            if min(below, above) >= 0.075 * span { widths.append((below + above) * 0.5) }
        }
        guard widths.count >= (bands.count + 1) / 2 else { return nil }
        let half = widths.sorted()[widths.count / 2]
        // Project the measured centers back to the tip. A steep diagonal
        // can pass through the middle yet start well to one side. Use only
        // widely spaced pairs so a broken edge has little leverage.
        if centers.count >= 3 {
            var intercepts: [Double] = []
            for (i, a) in centers.enumerated() {
                for b in centers.dropFirst(i + 1) where b.along - a.along > span * 0.35 {
                    let slope = (b.across - a.across) / (b.along - a.along)
                    intercepts.append(a.across - a.along * slope)
                }
            }
            if intercepts.count >= 2 && abs(intercepts.sorted()[intercepts.count / 2]) > 0.46 * half {
                return nil
            }
        }
        return RadarAxis(angle: axis.angle, length: axis.length, halfWidth: half + 2, offset: axis.offset)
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
        let scale: Double

        init(pixels: ImagePixels, cursor: CGPoint, angle: Double, radius: Int, scale: Double) {
            self.scale = scale
            self.pixels = pixels
            let xStep = cos(angle), yStep = sin(angle)
            dx = xStep
            dy = yStep
            let origin = cursor
            var row: [RGB] = []
            var first = 0
            for i in -min(60, radius / 3)...(radius + 18) {
                let x = Int(((origin.x + Double(i) * xStep) * scale).rounded())
                let y = Int(((origin.y + Double(i) * yStep) * scale).rounded())
                guard (0..<pixels.width).contains(x), (0..<pixels.height).contains(y) else { continue }
                if row.isEmpty { first = i }
                row.append(pixels.color(x: x, y: y))
            }
            samples = row
            cursorIndex = -first
            start = CGPoint(x: origin.x + Double(first) * xStep, y: origin.y + Double(first) * yStep)
        }

        func point(_ index: Int, across distance: Double = 0) -> CGPoint {
            CGPoint(x: (start.x + Double(index) * dx - distance * dy) * scale,
                    y: (start.y + Double(index) * dy + distance * dx) * scale)
        }

        func neighbor(at index: Int, across distance: Double) -> RGB? {
            let p = point(index, across: distance)
            let x = Int(p.x.rounded()), y = Int(p.y.rounded())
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
                               radius: Int, offset: CGPoint) -> Proposal? {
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
        }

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
        let axis = RadarAxis(angle: angle, length: length, halfWidth: max(width + 2, span * 0.14),
                             offset: offset)
        let quality = -5 * outlier - 45 * error - 0.18 * hypot(offset.x, offset.y)
        let lo = max(0, stripes[0].range.lowerBound - 1)
        let hi = min(probe.samples.count - 1, edge)
        return Proposal(axis: axis, start: probe.point(lo), end: probe.point(hi), quality: quality)
    }
}

struct RadarAxis {
    let angle: Double  // clockwise from the positive x axis in image space
    let length: Double
    let halfWidth: Double
    let offset: CGPoint

    var distance: Double {
        hypot(offset.x + cos(angle) * length, offset.y + sin(angle) * length)
    }

    func overlaps(_ other: RadarAxis) -> Bool {
        let delta = abs(atan2(sin(angle - other.angle), cos(angle - other.angle)))
        guard delta < 0.55 else { return false }
        // Compare the physical midpoints along the normal to the mean axis.
        let normal = angle + atan2(sin(other.angle - angle), cos(other.angle - angle)) / 2
        func lateral(_ m: RadarAxis) -> Double {
            let x = m.offset.x + cos(m.angle) * m.length / 2
            let y = m.offset.y + sin(m.angle) * m.length / 2
            return y * cos(normal) - x * sin(normal)
        }
        return abs(lateral(self) - lateral(other)) < (halfWidth + other.halfWidth) * 0.8
    }

    /// Moving the tip along the same axis does not provide new evidence.
    /// Require a lateral change at the tip or near the far end of the part.
    func sameLine(as other: RadarAxis) -> Bool {
        let across = (other.offset.y - offset.y) * cos(angle) - (other.offset.x - offset.x) * sin(angle)
        let far = across + sin(other.angle - angle) * min(length, other.length)
        return max(abs(across), abs(far)) < 1.5
    }
}

struct RadarMatch {
    let result: HoverReading
    let axis: RadarAxis
    let rank: Double
    var angle: Double { axis.angle }
    var length: Double { axis.length }
    var halfWidth: Double { axis.halfWidth }
    var offset: CGPoint { axis.offset }
    var distance: Double { axis.distance }
    private(set) var confirmationRadius = 0.0
    private(set) var agreements = 1

    init(result: HoverReading, axis: RadarAxis, rank: Double) {
        self.result = result
        self.axis = axis
        self.rank = rank
    }

    /// Plan each stop against the frozen capture. A window starts at the
    /// nearest qualifying endpoint and never slides as stronger hits arrive.
    /// Space resumes at the window edge with every other barrel still eligible.
    static func schedule(_ hits: [RadarMatch], radius: Double) -> [RadarMatch] {
        var remaining = hits.filter { $0.distance <= radius }.sorted { $0.distance < $1.distance }
        var stops: [RadarMatch] = []
        while let first = remaining.first {
            let limit = min(radius, first.distance * 1.20)
            let window = remaining.prefix { $0.distance <= limit }
            var winner = first
            var best = -Double.infinity
            for hit in window {
                let local = window.filter { hit.axis.overlaps($0.axis) }
                // Count agreement among comparably well measured lines. Many
                // weak oblique cuts must not outvote a clean centered scan.
                let floor = (local.map(\.rank).max() ?? hit.rank) - 13
                guard hit.rank >= floor else { continue }
                let neighbors = local.filter { $0.rank >= floor }
                let agreeing = neighbors.filter { $0.result.colors == hit.result.colors }
                let count = Double(agreeing.count)
                let average = agreeing.reduce(0.0) { $0 + $1.rank } / count
                // Corroboration has diminishing returns. Penalize disagreement
                // at the same location, never a separate nearby component.
                let support = 18 * (1 - 1 / count) - 30 * (1 - count / Double(neighbors.count))
                let score = 0.6 * average + 0.4 * hit.rank + support
                if score > best {
                    best = score
                    winner = hit
                    winner.agreements = agreeing.count
                }
            }
            winner.confirmationRadius = limit
            stops.append(winner)
            remaining.removeAll { winner.axis.overlaps($0.axis) }
        }
        return stops
    }

    /// Finish a full 25 ms search turn at the confirmation radius. The
    /// overlay still outlines the actual winning resistor, not the window.
    func arrival(speed: Double) -> Double {
        max(distance, confirmationRadius) / speed + 0.025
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
