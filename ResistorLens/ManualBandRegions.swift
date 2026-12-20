import Foundation
import CoreGraphics

/// Coordinates are in the unzoomed capture, so reversing the endpoints only
/// changes the order of the regions. Never measure from the rendered overlay.
struct BandRegion {
    let outline: [CGPoint]
    let core: [CGPoint]
    let sampleCount: Int

    func contains(_ point: CGPoint) -> Bool {
        let path = CGMutablePath()
        path.addLines(between: outline)
        path.closeSubpath()
        return path.contains(point)
    }
}

/// Shared second pass for manual and radar scans. The line detector supplies the stripe count,
/// approximate positions, and the fallback decision for each individual band.
struct ManualBandRegions {
    private struct Seed {
        let center: Double
        let width: Double
        let clipped: Bool
    }

    private struct Slice {
        let row: Int
        let left: Int
        let right: Int
        let interior: [RGB]
        let median: RGB
        let body: RGB
        var center: Double { Double(left + right) / 2 }
        var width: Int { right - left + 1 }
    }

    private struct Measurement {
        let region: BandRegion
        let color: RGB
        let support: Double
        let contrast: Double
    }

    private let pixels: ImagePixels
    private let start: CGPoint
    private let dx: Double
    private let dy: Double
    private let steps: Int
    private let padding: Int
    private let rows: Int
    private let strideY: Double
    private let seeds: [Seed]

    init?(pixels: ImagePixels, start: CGPoint, end: CGPoint, bands: [BandEstimate]) {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length.isFinite, length >= 36, (4...6).contains(bands.count) else { return nil }
        // Bound the work during live endpoint drags. Use native pixels on small images.
        let n = min(360, Int(length.rounded()))
        let pad = max(4, n / 9)
        let radius = max(6, Int(length * 0.46))
        let half = min(60, radius)
        var anchors: [Seed] = []
        for band in bands {
            guard let range = band.fraction else { return nil }
            let left = range.lowerBound * Double(n)
            let right = range.upperBound * Double(n)
            let center = (left + right) / 2 + Double(pad)
            if let last = anchors.last, center - last.center < 4 { return nil }
            anchors.append(Seed(center: center, width: max(3, right - left + 1),
                                clipped: left < 1 || right > Double(n - 1)))
        }
        self.pixels = pixels
        self.start = start
        dx = (end.x - start.x) / Double(n)
        dy = (end.y - start.y) / Double(n)
        steps = n
        padding = pad
        rows = half
        strideY = Double(radius) / Double(half) * Double(n) / length
        seeds = anchors
    }

    private func point(_ column: Double, _ row: Double) -> CGPoint {
        let u = column - Double(padding), v = row * strideY
        return CGPoint(x: start.x + dx * u - dy * v, y: start.y + dy * u + dx * v)
    }

    private func edgePoint(_ column: Double, _ row: Double) -> CGPoint {
        let p = point(column, row)
        return CGPoint(x: min(Double(pixels.width), max(0, p.x + 0.5)),
                       y: min(Double(pixels.height), max(0, p.y + 0.5)))
    }

    private func median(_ values: [RGB]) -> RGB {
        func middle(_ key: KeyPath<RGB, Double>) -> Double {
            let channel = values.map { $0[keyPath: key] }.sorted()
            return (channel[(channel.count - 1) / 2] + channel[channel.count / 2]) / 2
        }
        return RGB(r: middle(\.r), g: middle(\.g), b: middle(\.b))
    }

    /// Compare each stripe with the ceramic in its adjacent gaps on this
    /// particular row. The body gets darker toward the edges of a cylinder.
    private func trace(_ row: Int, shift: Double) -> [Slice?] {
        let empty = [Slice?](repeating: nil, count: seeds.count)
        let origin = point(0, Double(row))
        var line: [RGB] = []
        let last = steps + 2 * padding
        var lo = last + 1, hi = -1
        line.reserveCapacity(last + 1)
        for x in 0...last {
            let px = Int((origin.x + dx * Double(x)).rounded())
            let py = Int((origin.y + dy * Double(x)).rounded())
            if px >= 0 && px < pixels.width && py >= 0 && py < pixels.height {
                lo = min(lo, x)
                hi = x
            }
            line.append(pixels.color(x: px, y: py))
        }
        guard hi - lo > steps / 2 else { return empty }
        var gaps: [Int] = []
        for i in 1..<seeds.count {
            let a = seeds[i - 1], b = seeds[i]
            let gap = (a.center + b.center) / 2 + (a.width - b.width) / 4 + shift
            gaps.append(Int(gap.rounded()))
        }
        guard let first = gaps.first, let final = gaps.last,
              first > lo, final < hi else { return empty }
        let ceramic = gaps.map { median(Array(line[($0 - 1)...($0 + 1)])) }
        var result = empty
        for i in seeds.indices {
            let seed = seeds[i]
            let a = i == 0 ? lo : gaps[i - 1]
            let b = i == gaps.count ? hi : gaps[i]
            let center = seed.center + shift
            guard b - a >= 4, center >= Double(a), center <= Double(b) else { continue }
            let body = RGB.average([ceramic[max(0, i - 1)], ceramic[min(i, ceramic.count - 1)]])
            // Locate two half-contrast crossings. Smooth only the edge
            // response, keeping the original pixels for the eventual mask.
            var signal = [Double](repeating: 0, count: b - a + 1)
            for x in a...b {
                let c = line[x]
                signal[x - a] = max(abs(c.r - body.r), abs(c.g - body.g), abs(c.b - body.b))
            }
            if seed.width >= 5 {
                let raw = signal
                for x in 1..<(signal.count - 1) {
                    signal[x] = (raw[x - 1] + 2 * raw[x] + raw[x + 1]) / 4
                }
            }
            let mid = Int(center.rounded()) - a
            let search = max(2, Int(seed.width * 0.6))
            var peak = mid
            for j in max(0, mid - search)...min(signal.count - 1, mid + search) {
                if signal[j] > signal[peak] { peak = j }
            }
            guard signal[peak] >= 13 else { continue }
            let half = max(8, signal[peak] * 0.48)
            var left = peak, right = peak
            while left > 0 && signal[left - 1] >= half { left -= 1 }
            while right + 1 < signal.count && signal[right + 1] >= half { right += 1 }
            left += a
            right += a
            let width = right - left + 1
            let ratio = Double(width) / seed.width
            guard width >= 3, ratio >= 0.40, ratio <= (seed.clipped ? 2.9 : 1.95),
                  abs(Double(left + right) / 2 - center) <= max(2.5, seed.width * (seed.clipped ? 1.05 : 0.72)),
                  (left > a || (i == 0 && lo > 0)),
                  (right < b || (i == gaps.count && hi < last)) else { continue }
            let inset = max(1, width / 5)
            let core = Array(line[(left + inset)...(right - inset)])
            result[i] = Slice(row: row, left: left, right: right, interior: core,
                              median: median(core), body: body)
        }
        return result
    }

    /// Follow the common horizontal drift of the stripes, then locate the
    /// contiguous body crossing the user's line. Do not join adjacent parts.
    private func tracks() -> [[Slice]] {
        var columns = [[Slice]](repeating: [], count: seeds.count)
        let minimum = (seeds.count + 1) / 2
        for sign in [-1, 1] {
            var shift = 0.0
            var misses = 0
            for distance in 0...rows {
                let row = sign * distance
                let slices = trace(row, shift: shift)
                let offsets = slices.indices.compactMap { i in
                    slices[i].map { $0.center - seeds[i].center }
                }.sorted()
                if offsets.count >= minimum {
                    let drift = offsets[offsets.count / 2]
                    let cap = Double(steps) * 0.075
                    shift = min(cap, max(-cap, shift + max(-1, min(1, drift - shift))))
                    misses = 0
                } else {
                    misses += 1
                    // Allow a brief interruption from a reflection, or a
                    // wider one when the scan line itself lies on glare.
                    let limit = max(2, rows / 9)
                    if misses > limit && (distance > rows / 4 || misses <= distance) { break }
                }
                if row == 0 && sign == 1 { continue }
                for i in slices.indices {
                    if let slice = slices[i] { columns[i].append(slice) }
                }
            }
        }
        return columns.map { $0.sorted { $0.row < $1.row } }
    }

    /// A mask is a run of observed interior pixels per row. Drop irregular
    /// edge pairs, trim the light and dark tails and find the largest group
    /// of rows with a similar Lab color. Isolated bright flecks are rejected
    /// again at pixel level rather than bleached into the measured pigment.
    private func luma(_ c: RGB) -> Double { 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

    private func measure(_ track: [Slice]) -> Measurement? {
        guard track.count >= 6 else { return nil }
        let typical = track.map(\.width).sorted()[track.count / 2]
        let usable = track.filter { $0.width * 2 >= typical && $0.width * 2 <= typical * 3 + 1 }
        guard usable.count >= 6, let first = usable.first, let last = usable.last,
              usable.count * 2 >= last.row - first.row + 1,
              first.row <= rows / 5, last.row >= -rows / 5 else { return nil }
        let ordered = usable.sorted { luma($0.median) < luma($1.median) }
        let trim = ordered.count / 10
        let middle = Array(ordered[trim..<(ordered.count - trim)])
        let labs = middle.map { $0.median.lab }
        var best = -1.0, mode = labs[labs.count / 2]
        for candidate in labs {
            var score = 0.0
            for other in labs { score += max(0, 1 - candidate.distance(to: other) / 18) }
            if score > best { best = score; mode = candidate }
        }
        var samples: [RGB] = [], votes = 0
        for i in middle.indices where labs[i].distance(to: mode) <= 19 {
            let before = samples.count
            for pixel in middle[i].interior where pixel.lab.distance(to: mode) <= 23 {
                samples.append(pixel)
            }
            if samples.count > before { votes += 1 }
        }
        guard samples.count >= 8, votes * 2 >= middle.count else { return nil }
        let color = RGB.average(samples)
        let contrast = color.lab.distance(to: median(usable.map(\.body)).lab)
        guard contrast >= 6 else { return nil }

        // Trace the actual row bounds, smoothing one-row edge jitter. The
        // connecting contour can bridge glare, but never samples missing rows.
        func contour(_ inset: Bool) -> [CGPoint] {
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in usable.indices {
                let s = usable[i]
                let around = usable[max(0, i - 1)...min(usable.count - 1, i + 1)]
                let a = around.map(\.left).sorted()[around.count / 2]
                let b = around.map(\.right).sorted()[around.count / 2]
                let margin = inset ? max(1, (b - a + 1) / 5) : 0
                let y = Double(s.row) + (i == 0 ? -0.5 : (i == usable.count - 1 ? 0.5 : 0))
                left.append(edgePoint(Double(a + margin) - 0.5, y))
                right.append(edgePoint(Double(b - margin) + 0.5, y))
            }
            return left + right.reversed()
        }
        let region = BandRegion(outline: contour(false), core: contour(true), sampleCount: samples.count)
        return Measurement(region: region, color: color,
                           support: Double(votes) / Double(middle.count), contrast: contrast)
    }

    func refine(_ bands: [BandEstimate]) -> [BandEstimate] {
        let measurements = tracks().map(measure)
        guard measurements.compactMap({ $0 }).count >= 2 else { return bands }
        var result = bands
        for i in bands.indices {
            guard let m = measurements[i] else { continue }
            let old = bands[i]
            var color = old.color
            var confidence = old.confidencePercent
            let rgb = m.color
            // Keep the earlier surface analysis for metallic decisions:
            // its evidence includes the reflections excluded from the mask.
            if old.comparison == nil && ![.gold, .silver].contains(old.color) && m.support >= 0.65 {
                let candidate = ColorBandDetector.pigment(rgb, nearest: ColorBandDetector.nearestColor(to: rgb))
                let advantage = ColorBandDetector.distance(rgb, to: old.color) -
                                ColorBandDetector.distance(rgb, to: candidate)
                // Do not undo a white-balance correction just because the
                // raw pigment is far from a calibrated reference.
                if let prior = old.sample, rgb.lab.distance(to: prior.lab) >= 10,
                   advantage > 12, m.contrast > 15,
                   ColorBandDetector.distance(rgb, to: candidate) < 22,
                   candidate.digit != nil {
                    color = candidate
                }
                // Two red-looking rings can differ systematically in hue.
                // Use the redder ring on this part as a lighting reference.
                if old.color == .red, let tint = Self.warmTint(rgb), tint > 0.10 && tint < 0.30 {
                    for j in bands.indices where j != i && bands[j].color == .red {
                        guard let other = measurements[j], other.support >= 0.65,
                              let reference = Self.warmTint(other.color) else { continue }
                        if reference < 0.06, tint - reference > 0.18, rgb.r + 15 < other.color.r {
                            color = .brown
                        }
                    }
                }
                if color != old.color { confidence = min(confidence, 62) }
            }
            result[i] = BandEstimate(color: color, confidencePercent: confidence,
                                     sample: rgb, fraction: old.fraction, comparison: old.comparison,
                                     region: m.region)
        }
        // A second pass must not turn a legal reading into an illegal one.
        func valid(_ list: [BandEstimate]) -> Bool {
            let colors = list.map(\.color)
            return ResistorDecoder.decode(colors) != nil || ResistorDecoder.decode(Array(colors.reversed())) != nil
        }
        if valid(bands) && !valid(result) {
            for i in bands.indices where bands[i].color != result[i].color { result[i] = bands[i] }
        }
        return result
    }

    private static func warmTint(_ c: RGB) -> Double? {
        guard c.r - c.b > 65, c.r - c.g > 45 else { return nil }
        return (c.g - c.b) / (c.r - c.b)
    }
}
