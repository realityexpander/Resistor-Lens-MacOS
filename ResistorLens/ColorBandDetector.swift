import AppKit

/// The percentage is an uncalibrated image-quality heuristic, NOT the
/// probability that the named color is correct.
struct BandEstimate {
    let color: BandColor
    let confidencePercent: Int
    /// Interior sample before any palette substitution, and its position on the scan.
    var sample: RGB? = nil
    var fraction: ClosedRange<Double>? = nil
    var comparison: BandComparison? = nil
    var region: BandRegion? = nil
}

struct DetectionResult {
    let bands: [BandEstimate]
    let note: String
}

struct BandEntry {
    // Keep the detector's classification, including its surface analysis,
    // separate from the editable color. RGB alone can misclassify metals.
    let detectedColor: BandColor
    var color: BandColor
    let confidencePercent: Int?
    var manuallyEdited = false
    let sample: RGB?
    var fraction: ClosedRange<Double>?
    let comparison: BandComparison?
    let region: BandRegion?

    init(_ estimate: BandEstimate?) {
        detectedColor = estimate?.color ?? .unknown
        color = detectedColor
        confidencePercent = estimate?.confidencePercent
        sample = estimate?.sample
        fraction = estimate?.fraction
        comparison = estimate?.comparison
        region = estimate?.region
    }

    // The detector's sample already contains the measured interior pixels.
    // Re-rank that measurement against the legal pigments for this position.
    // Only the direction-specific copy is modified, never the captured entry.
    private(set) var adjustmentDistance: Double?

    func fitted(for role: BandRole) -> BandEntry {
        guard !manuallyEdited, let sample, color != .unknown, color != .none else { return self }
        let allowed = role.allowedColors
        if allowed.contains(color) && !(role == .digit(1) && color == .black) { return self }
        var best = Double.infinity
        var fitted = self
        for option in allowed where option != .unknown && option != .none {
            if role == .digit(1) && option == .black { continue }
            let distance = ColorBandDetector.distance(sample, to: option)
            if distance < best {
                best = distance
                fitted.color = option
                fitted.adjustmentDistance = distance
            }
        }
        return fitted
    }
}

/// Evaluate each direction independently. A gold tolerance stripe in one
/// interpretation may be a digit in the other.
struct BandInterpretation {
    let bands: [BandEntry]
    let reading: ResistorReading?
    let adjustments: [Double]

    init(_ entries: ArraySlice<BandEntry>, direction: ReadingDirection) {
        let count = entries.count
        bands = (0..<count).map { position in
            let index = direction.index(position, count: count)
            return entries[entries.startIndex + index].fitted(for: .at(position, total: count))
        }
        reading = ResistorDecoder.decode(bands.map(\.color))
        adjustments = bands.compactMap(\.adjustmentDistance)
    }

    /// Both modes choose the same order from the same captured bands.
    static func preferredDirection(_ entries: ArraySlice<BandEntry>,
                                   selected: ReadingDirection? = nil) -> ReadingDirection {
        let bandCount = entries.count
        let forward = BandInterpretation(entries, direction: .forward)
        let backward = BandInterpretation(entries, direction: .backward)
        if (forward.reading == nil) != (backward.reading == nil) {
            return forward.reading != nil ? .forward : .backward
        }
        if let selected { return selected }
        if forward.reading != nil {
            // Prefer intact readings, then fewer changes, then a closer
            // color match. Preserve the original gap tie-breaker.
            let a = forward.adjustments, b = backward.adjustments
            if a.count != b.count { return a.count < b.count ? .forward : .backward }
            let delta = a.reduce(0, +) - b.reduce(0, +)
            if abs(delta) > 0.001 { return delta < 0 ? .forward : .backward }
            func gap(_ direction: ReadingDirection) -> Double {
                let tolerance = bandCount == 4 ? 3 : 4
                let a = direction.index(tolerance - 1, count: bandCount)
                let b = direction.index(tolerance, count: bandCount)
                guard let left = entries[entries.startIndex + min(a, b)].fraction,
                      let right = entries[entries.startIndex + max(a, b)].fraction else { return 0 }
                return right.lowerBound - left.upperBound
            }
            if gap(.backward) > gap(.forward) + 0.04 { return .backward }
        }
        return .forward
    }
}

enum ReadingDirection {
    case forward, backward

    var label: String { self == .forward ? "1 → 2" : "2 → 1" }

    // The mapping works in either direction. Samples always stay in endpoint order.
    func index(_ index: Int, count: Int) -> Int {
        self == .forward ? index : count - 1 - index
    }
}

struct RGB: Equatable {
    var hex: String {
        String(format: "#%02X%02X%02X", Int(r.rounded()), Int(g.rounded()), Int(b.rounded()))
    }

    let r: Double
    let g: Double
    let b: Double
    static func average(_ values: [RGB]) -> RGB {
        guard !values.isEmpty else { return RGB(r: 0, g: 0, b: 0) }
        return RGB(r: values.reduce(0) { $0 + $1.r } / Double(values.count),
                   g: values.reduce(0) { $0 + $1.g } / Double(values.count),
                   b: values.reduce(0) { $0 + $1.b } / Double(values.count))
    }
    var lab: Lab {
        func linear(_ x: Double) -> Double {
            let c = x / 255.0
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = linear(self.r), g = linear(self.g), b = linear(self.b)
        let x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047
        let y = (r * 0.2126729 + g * 0.7151522 + b * 0.0721750)
        let z = (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883
        func f(_ value: Double) -> Double {
            value > 0.008856 ? cbrt(value) : (7.787 * value + 16.0 / 116.0)
        }
        return Lab(l: 116 * f(y) - 16,
                   a: 500 * (f(x) - f(y)),
                   b: 200 * (f(y) - f(z)))
    }
}

struct Lab {
    var l: Double, a: Double, b: Double
    func distance(to other: Lab) -> Double {
        sqrt(pow(l - other.l, 2) + pow(a - other.a, 2) + pow(b - other.b, 2))
    }
}

/// The rendered RGBA buffer stores the top row of the CGImage first.
struct ImagePixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(image: CGImage) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 16000, height <= 16000 else { return nil }
        self.width = width
        self.height = height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let address = buffer.baseAddress,
                  let context = CGContext(data: address,
                                          width: width, height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                      CGBitmapInfo.byteOrder32Big.rawValue) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        self.bytes = pixels
    }

    func color(x: Int, y: Int) -> RGB {
        let cx = min(width - 1, max(0, x))
        let cy = min(height - 1, max(0, y))
        let offset = (cy * width + cx) * 4
        return RGB(r: Double(bytes[offset]),
                   g: Double(bytes[offset + 1]),
                   b: Double(bytes[offset + 2]))
    }
}

/// Manual and hover scans share the full pixel-to-band pipeline. Only the
/// source of the endpoints differs (dragged line vs. a candidate radar axis).
enum ColorBandDetector {
    static func detect(image: CGImage,
                       screenFrame: CGRect,
                       from start: CGPoint,
                       to end: CGPoint,
                       preferredCount: Int = 0) -> DetectionResult {
        guard screenFrame.width > 0, screenFrame.height > 0 else {
            return DetectionResult(bands: [], note: "Choose a line on an active screen.")
        }
        func pixel(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - screenFrame.minX) * CGFloat(image.width) / screenFrame.width,
                    y: (screenFrame.maxY - p.y) * CGFloat(image.height) / screenFrame.height)
        }
        return detect(image: image, pixelStart: pixel(start), pixelEnd: pixel(end), preferredCount: preferredCount)
    }

    static func detect(image: CGImage, pixelStart start: CGPoint, pixelEnd end: CGPoint,
                       preferredCount: Int = 0) -> DetectionResult {
        guard let pixels = ImagePixels(image: image) else {
            return DetectionResult(bands: [], note: "Image could not be read. Choose the colors manually.")
        }

        return detect(pixels: pixels, pixelStart: start, pixelEnd: end, preferredCount: preferredCount)
    }

    // Every probe uses the same normalized coordinate system, independent of
    // display scale, crop rotation and drag direction. Fractions remain in 1→2 order.
    private static let sampleCount = 360

    private struct Stripe {
        let row: Int
        let start: Int
        let end: Int
        let sample: RGB
        let contrast: Double
        let edge: Double
        var center: Int { (start + end) / 2 }
        var strength: Double { min(edge, contrast) }
    }

    private struct Candidate {
        let band: BandEstimate
        let center: Double
        let width: Double
        let quality: Double
    }

    /// Reuse the crop's pixel buffer. Neither the guide nor the endpoint badges
    /// are rendered into that buffer, even during a live drag.
    static func detect(pixels: ImagePixels, pixelStart start: CGPoint, pixelEnd end: CGPoint,
                       preferredCount: Int = 0) -> DetectionResult {
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let length = hypot(dx, dy)
        guard length.isFinite, length > 15 else {
            return DetectionResult(bands: [], note: "Draw a longer line across all the bands.")
        }
        // Include close neighbors for thin parts, and farther rows to
        // recover bands that disappear in a broad specular highlight.
        let radius = max(3, min(length * 0.207, Double(min(pixels.width, pixels.height)) * 0.45))
        let offsets = [0, max(1, radius * 0.16), max(2, radius * 0.56), radius]
        var probes: [[Stripe]] = []
        for row in -3...3 {
            let offset = row < 0 ? -offsets[-row] : offsets[row]
            let x = Double(start.x) - dy * offset / length
            let y = Double(start.y) + dx * offset / length
            // Don't count a row of clamped boundary pixels as independent support.
            guard min(x, x + dx) >= -0.5, max(x, x + dx) < Double(pixels.width) + 0.5,
                  min(y, y + dy) >= -0.5, max(y, y + dy) < Double(pixels.height) + 0.5 else { continue }
            var samples: [RGB] = []
            samples.reserveCapacity(sampleCount)
            for i in 0..<sampleCount {
                let t = Double(i) / Double(sampleCount - 1)
                samples.append(pixels.color(x: Int((x + dx * t).rounded()),
                                            y: Int((y + dy * t).rounded())))
            }
            let stripes = findStripes(samples, row: row)
            if stripes.count >= 2 { probes.append(stripes) }
        }
        let candidates = correctDimNeutrals(align(probes))
        let forced = (4...6).contains(preferredCount)
        let initial = fit(candidates, count: forced ? preferredCount : 0)
        let surface = BandSurface(pixels: pixels, start: start, end: end)
        let baseline = surface?.refine(initial, preferredCount: preferredCount) ?? initial
        let regions = ManualBandRegions(pixels: pixels, start: start, end: end, bands: baseline)
        let bands = regions?.refine(baseline) ?? baseline
        let n = bands.count
        let note: String
        if n < (forced ? preferredCount : 4) {
            note = "Found \(n) supported bands. Adjust the line or complete the uncertain colors in the band editor."
        } else if forced {
            note = "Fitted \(n) bands across the full line. Select Auto to estimate the band count again."
        } else {
            note = "Estimated \(n) bands. Select a reading for the preview, editor, Copy and Speak."
        }
        return DetectionResult(bands: bands, note: note)
    }

    // Smooth high-frequency noise and estimate the body separately on each row.
    // A change in either luminance or chroma can be an edge. A stripe needs two
    // edges except at the endpoints, which may be inside the first/last band.
    private static func findStripes(_ samples: [RGB], row: Int) -> [Stripe] {
        let last = samples.count - 1
        var smooth: [RGB] = []
        smooth.reserveCapacity(samples.count)
        for i in samples.indices {
            var r = 0.0, g = 0.0, b = 0.0
            for k in (i - 2)...(i + 2) {
                let c = samples[max(0, min(last, k))]
                r += c.r
                g += c.g
                b += c.b
            }
            smooth.append(RGB(r: r / 5, g: g / 5, b: b / 5))
        }
        func median(_ channel: KeyPath<RGB, Double>) -> Double {
            let sorted = smooth.map { $0[keyPath: channel] }.sorted()
            return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        let body = RGB(r: median(\.r), g: median(\.g), b: median(\.b)).lab
        let curve = smooth.map(\.lab)
        let signal = curve.map { $0.distance(to: body) }
        var result: [Stripe] = []
        var cursor = 0
        while cursor <= last {
            guard signal[cursor] >= 8 else { cursor += 1; continue }
            var lo = cursor, hi = cursor
            var peak = signal[cursor]
            // Close tiny holes in a painted stripe, retaining real body gaps
            // even if the ink on both sides has the same color.
            cursor += 1
            while cursor <= last && cursor - hi <= 3 {
                if signal[cursor] >= 8 {
                    hi = cursor
                    peak = max(peak, signal[cursor])
                }
                cursor += 1
            }
            guard peak >= 9 else { continue }
            let halfHeight = peak * 0.52
            while signal[lo] < halfHeight { lo += 1 }
            while signal[hi] < halfHeight { hi -= 1 }
            let width = hi - lo + 1
            guard (4...67).contains(width) else { continue }
            let delta = min(7, max(2, width / 3))
            var edge = peak
            if lo > 3 {
                edge = min(edge, curve[max(0, lo - delta)].distance(to: curve[lo + delta]))
            }
            if hi < last - 3 {
                edge = min(edge, curve[hi - delta].distance(to: curve[min(last, hi + delta)]))
            }
            guard edge >= 4 else { continue }
            let center = samples[(lo + width / 4)...(hi - width / 4)]
            result.append(Stripe(row: row, start: lo, end: hi, sample: RGB.average(Array(center)),
                                 contrast: peak, edge: edge))
        }
        return result
    }

    // Keep rows that agree with the target near the pointer. An adjacent
    // component, lead or reflection on a single row must not supply extra bands.
    private static func align(_ probes: [[Stripe]]) -> [Candidate] {
        let tolerance = 14 // just under 4% of the line
        guard let anchor = probes.filter({ $0.count >= 3 }).min(by: {
            abs($0[0].row) < abs($1[0].row)
        }) else { return [] }
        let matching = probes.filter { row in
            row.filter { item in
                anchor.contains { abs($0.center - item.center) <= tolerance }
            }.count >= 2
        }
        guard matching.count > 1 || anchor[0].row == 0 else { return [] }
        var pool = matching.flatMap { $0 }.sorted { $0.strength > $1.strength }
        var result: [Candidate] = []
        while let seed = pool.first {
            var seen = Set<Int>()
            var group: [Stripe] = []
            for stripe in pool where abs(stripe.center - seed.center) <= tolerance {
                if seen.insert(stripe.row).inserted { group.append(stripe) }
            }
            pool.removeAll { abs($0.center - seed.center) <= tolerance }
            guard group.count >= min(matching.count, 2) else { continue }
            let start = group.map(\.start).sorted()[group.count / 2]
            let end = group.map(\.end).sorted()[group.count / 2]
            let scale = Double(sampleCount - 1)
            let fraction = (Double(start) / scale)...(Double(end) / scale)
            // Combine the best-supported interiors. Rows washed out by a
            // highlight still contribute position but do not bleach the sample.
            let strong = group.prefix(3).filter { $0.strength >= seed.strength * 0.68 }
            let ink = strong.map(\.sample)
            let sample = RGB.average(ink)
            let width = end - start + 1
            let match = classify(region: ink, contrast: seed.contrast, size: width)
            let support = Double(group.count) / Double(matching.count)
            let quality = min(1, support * 1.25) * 0.6 + min(1, seed.strength / 18) * 0.4
            let color = pigment(sample, nearest: match.color)
            let uncertain = color != match.color || group.count == 1 || seed.contrast < 15
            let score = Int((Double(match.confidence) * (0.65 + 0.35 * quality)).rounded())
            let band = BandEstimate(color: color, confidencePercent: max(10, min(uncertain ? 55 : 98, score)),
                                    sample: sample, fraction: fraction)
            result.append(Candidate(band: band, center: Double(start + end) / 2,
                                    width: Double(width), quality: quality))
        }
        // Bound the layout search cost when dragging over a noisy background.
        return result.sorted { $0.quality > $1.quality }.prefix(10).sorted { $0.center < $1.center }
    }

    // Hue is more stable than absolute lightness in the shadow of the cylinder.
    // Keep the measured RGB unchanged for inspection and flag ambiguous matches.
    static func pigment(_ c: RGB, nearest: BandColor) -> BandColor {
        let high = max(c.r, c.g, c.b)
        let spread = high - min(c.r, c.g, c.b)
        if high < 96 && spread < 28 { return .black }
        if c.r > 84, c.r - c.g > 40, abs(c.g - c.b) < spread * 0.24 { return .red }
        if c.r > 145, c.r > c.g, c.g > c.b, spread > 90 {
            let hue = (c.g - c.b) / spread
            if (0.79...1).contains(hue) { return .yellow }
            if (0.31...0.53).contains(hue) { return .orange }
        }
        return nearest
    }

    // A dim silver stripe can have the same brightness as nominal gray.
    // Infer a shared exposure only if a neutral black stripe and colored ink
    // independently support it. Never brighten an isolated gray sample.
    private static func correctDimNeutrals(_ candidates: [Candidate]) -> [Candidate] {
        guard let black = references.first(where: { $0.0 == .black })?.1,
              let dark = candidates.first(where: { $0.band.color == .black })?.band.sample,
              max(dark.r, dark.g, dark.b) - min(dark.r, dark.g, dark.b) <= 4 else { return candidates }
        let blackLevel = (dark.r + dark.g + dark.b) / (black.r + black.g + black.b)
        guard (0.55...0.95).contains(blackLevel) else { return candidates }
        var levels: [Double] = []
        for candidate in candidates {
            guard let sample = candidate.band.sample,
                  let reference = references.first(where: { $0.0 == candidate.band.color })?.1,
                  max(reference.r, reference.g, reference.b) - min(reference.r, reference.g, reference.b) > 70
            else { continue }
            let level = (sample.r + sample.g + sample.b) / (reference.r + reference.g + reference.b)
            guard abs(level - blackLevel) < 0.08,
                  abs(sample.r - level * reference.r) < 12,
                  abs(sample.g - level * reference.g) < 12,
                  abs(sample.b - level * reference.b) < 12 else { continue }
            levels.append(level)
        }
        guard !levels.isEmpty else { return candidates }
        let exposure = levels.sorted()[levels.count / 2]
        return candidates.map { candidate in
            let band = candidate.band
            guard band.color == .gray || band.color == .silver, let rgb = band.sample,
                  max(rgb.r, rgb.g, rgb.b) - min(rgb.r, rgb.g, rgb.b) < 12 else { return candidate }
            let corrected = RGB(r: min(255, rgb.r / exposure), g: min(255, rgb.g / exposure),
                                b: min(255, rgb.b / exposure))
            let match = nearest(to: corrected.lab)
            guard match.distance < 10, match.color != band.color,
                  match.color == .silver || match.color == .white else { return candidate }
            // Report the original measured sample, with a review flag for the inference.
            let adjusted = BandEstimate(color: match.color, confidencePercent: min(55, band.confidencePercent),
                                        sample: rgb, fraction: band.fraction)
            return Candidate(band: adjusted, center: candidate.center, width: candidate.width,
                             quality: candidate.quality)
        }
    }

    // Try whole layouts, with a separate score for each orientation. A pale
    // metallic stripe may be much closer to tan ceramic than to a flat gold
    // swatch. Require a separated tolerance position and warm ink for that cue.
    private static func evaluate(_ layout: [Candidate]) -> (score: Double, bands: [BandEstimate]) {
        var bands = layout.map(\.band)
        let tolerance = layout.count == 4 ? 3 : 4
        // Physical spacing must be positive even when evaluating 2 → 1.
        let gaps = (1..<layout.count).map { abs(layout[$0].center - layout[$0 - 1].center) }
        let pitch = gaps.prefix(tolerance - 1).reduce(0, +) / Double(tolerance - 1)
        let separated = gaps[tolerance - 1] > 1.34 * pitch
        let end = bands[tolerance]
        if separated, let sample = end.sample, sample.r > 155,
           (12...65).contains(sample.r - sample.g), sample.g - sample.b > 15,
           sample.r - sample.b < 100, end.color != .gold, end.confidencePercent < 75,
           let gold = referenceLabs.first(where: { $0.0 == .gold })?.1,
           sample.lab.distance(to: gold) <= nearest(to: sample.lab).distance + 8 {
            bands[tolerance] = BandEstimate(color: .gold, confidencePercent: min(50, end.confidencePercent),
                                            sample: sample, fraction: end.fraction)
        }
        let valid = ResistorDecoder.decode(bands.map(\.color)) != nil
        var score = valid ? 0.48 : 0.0
        if separated { score += 0.15 }
        for gap in gaps.prefix(tolerance - 1) {
            score -= min(0.48, abs(gap / max(1, pitch) - 1) * 0.68)
        }
        return (score, bands)
    }

    private static func fit(_ candidates: [Candidate], count: Int) -> [BandEstimate] {
        guard candidates.count >= 4 else { return candidates.map(\.band) }
        var bestScore = -Double.infinity
        var best: [BandEstimate] = []
        let target = min(count, candidates.count)
        // At most ten verified candidates. Enumerate 4/5/6-band subsets, or
        // only the requested size. A count override never takes a prefix.
        for mask in 0..<(1 << candidates.count) {
            let n = mask.nonzeroBitCount
            guard (4...6).contains(n), target == 0 || n == target else { continue }
            let row = candidates.indices.compactMap { (mask & (1 << $0)) != 0 ? candidates[$0] : nil }
            let widths = row.map(\.width).sorted()
            let width = widths[n / 2]
            var score = (row[n - 1].center - row[0].center) / Double(sampleCount) * 5
            for i in row.indices {
                // Charge for each extra stripe so a faint edge on a single
                // shoulder cannot win simply because six terms beat four.
                score += (row[i].quality - 0.60) * 2.6
                let ratio = row[i].width / width
                if ratio < 0.4 || ratio > 2.2 { score -= 0.65 }
                if i > 0 && row[i].center - row[i - 1].center < 1.2 * width { score -= 1.1 }
            }
            let forward = evaluate(row)
            let backward = evaluate(Array(row.reversed()))
            score += max(forward.score, backward.score)
            if score > bestScore {
                bestScore = score
                best = forward.score >= backward.score ? forward.bands : Array(backward.bands.reversed())
            }
        }
        return best
    }

    // Representative sRGB swatches, not calibrated real-world pigment samples.
    private static let references: [(BandColor, RGB)] = [
        (.black, RGB(r: 23, g: 23, b: 23)),
        (.brown, RGB(r: 105, g: 54, b: 26)),
        (.red, RGB(r: 210, g: 35, b: 38)),
        (.orange, RGB(r: 244, g: 112, b: 18)),
        (.yellow, RGB(r: 245, g: 210, b: 39)),
        (.green, RGB(r: 30, g: 141, b: 59)),
        (.blue, RGB(r: 29, g: 77, b: 202)),
        (.violet, RGB(r: 140, g: 61, b: 182)),
        (.gray, RGB(r: 129, g: 129, b: 129)),
        (.white, RGB(r: 242, g: 242, b: 242)),
        (.gold, RGB(r: 199, g: 154, b: 50)),
        (.silver, RGB(r: 189, g: 191, b: 196))
    ]

    private static let referenceLabs = references.map { ($0.0, $0.1.lab) }

    /// Match an individual magnifier pixel without imposing the stripe-width test.
    static func nearestColor(to pixel: RGB) -> BandColor { nearest(to: pixel.lab).color }

    static func distance(_ color: RGB, to reference: BandColor) -> Double {
        guard let swatch = referenceLabs.first(where: { $0.0 == reference }) else { return .infinity }
        return color.lab.distance(to: swatch.1)
    }

    private static func nearest(to sample: Lab) -> (color: BandColor, distance: Double, second: Double) {
        let matches = referenceLabs.map { ($0.0, sample.distance(to: $0.1)) }
            .sorted { $0.1 < $1.1 }
        guard let best = matches.first else { return (.unknown, 100, 100) }
        return (best.0, best.1, matches.dropFirst().first?.1 ?? best.1)
    }

    static func classify(region: [RGB], contrast: Double,
                                 size: Int) -> (color: BandColor, confidence: Int) {
        guard !region.isEmpty else { return (.unknown, 0) }
        let mean = RGB.average(region).lab
        let best = nearest(to: mean)
        // Three interpretable heuristics: closeness to a reference color,
        // separation from runner-up colors, and within-band consistency.
        // This is deliberately not a calibrated probability model.
        let fit = min(1.0, max(0.0, (65.0 - best.distance) / 55.0))
        let separation = min(1.0, max(0.0, (best.second - best.distance) / 35.0))
        let agreement = Double(region.filter { nearest(to: $0.lab).color == best.color }.count)
                      / Double(region.count)
        let contrastQuality = min(1.0, max(0.0, (contrast - 15.0) / 45.0))
        let widthQuality = min(1.0, max(0.0, Double(size) / 14.0))
        let percentage = 15.0 + 40.0 * fit + 23.0 * separation + 12.0 * agreement
                       + 6.0 * contrastQuality + 4.0 * widthQuality
        return (best.color, min(98, max(10, Int(percentage.rounded()))))
    }
}
