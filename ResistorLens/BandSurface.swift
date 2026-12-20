import Foundation
import CoreGraphics

/// Two competing color matches. Their relative weights are distinct from
/// the image-quality estimate used for the low-confidence warning.
struct BandComparison {
    let primary: BandColor
    let alternate: BandColor
    let primaryPercent: Int
    let reason: String
}

private extension RGB {
    var light: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var high: Double { max(r, g, b) }
    var chroma: Double { high - min(r, g, b) }
    func delta(_ c: RGB) -> Double { max(abs(r - c.r), abs(g - c.g), abs(b - c.b)) }
    static func middle(_ values: [RGB]) -> RGB {
        func median(_ channel: KeyPath<RGB, Double>) -> Double {
            let sorted = values.map { $0[keyPath: channel] }.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) * 0.5
        }
        return RGB(r: median(\.r), g: median(\.g), b: median(\.b))
    }
}

/// A small, oriented sample of the original image. Axis coordinates always
/// follow the user's line. A row runs ALONG the barrel, across all the rings.
struct BandSurface {
    private typealias Span = ClosedRange<Int>
    private let rows: [[RGB]]
    private let width: Int
    private let length: Double

    init?(pixels: ImagePixels, start: CGPoint, end: CGPoint, hoverRadius: Double? = nil) {
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let distance = hypot(dx, dy)
        guard distance.isFinite, distance >= 45 else { return nil }
        let compact = hoverRadius != nil
        let n = compact ? 100 : 180
        let radius = min(hoverRadius ?? .infinity, distance * 0.18, Double(min(pixels.width, pixels.height)) * 0.44)
        let half = min(compact ? 8 : 16, Int(radius))
        guard half >= 5 else { return nil }
        var grid: [[RGB]] = []
        for j in -half...half {
            let offset = radius * Double(j) / Double(half) / distance
            let x = Double(start.x) - dy * offset, y = Double(start.y) + dx * offset
            guard min(x, x + dx) >= -0.5, max(x, x + dx) < Double(pixels.width) + 0.5,
                  min(y, y + dy) >= -0.5, max(y, y + dy) < Double(pixels.height) + 0.5 else { continue }
            var line: [RGB] = []
            line.reserveCapacity(n)
            for i in 0..<n {
                let t = Double(i) / Double(n - 1)
                line.append(pixels.color(x: Int((x + dx*t).rounded()), y: Int((y + dy*t).rounded())))
            }
            grid.append(line)
        }
        // Flat diagrams and repeated 1D profiles contain no reflection evidence.
        guard grid.count >= 9 else { return nil }
        let middle = grid[grid.count / 2]
        let varying = grid.filter { row in
            var changes = 0
            for i in row.indices where row[i].delta(middle[i]) > 8 {
                changes += 1
                if changes >= 3 { return true }
            }
            return false
        }
        guard varying.count >= 2 else { return nil }
        width = n
        rows = grid
        length = distance
    }

    /// Estimate the recurring ceramic color. Cap the contribution of any
    /// one region so a broad stripe cannot outweigh several separated gaps.
    private func ceramic(_ profile: [RGB]) -> RGB {
        let labs = profile.map(\.lab)
        var best = -1.0, body = profile[0]
        for i in stride(from: 0, to: width, by: 3) {
            var score = 0.0
            for first in stride(from: 0, to: width, by: 15) {
                var subtotal = 0.0
                for j in first..<min(first + 15, width) {
                    subtotal += max(0, 1 - labs[i].distance(to: labs[j]) / 19)
                }
                score += min(6, subtotal)
            }
            if score > best {
                best = score
                body = profile[i]
            }
        }
        let reference = body.lab
        return RGB.middle(profile.filter { $0.lab.distance(to: reference) <= 14 })
    }

    /// A second segmentation pass for broad bands, interruptions from glare
    /// and near-invisible tolerance paint. Use a median across the cylinder.
    private func regions(_ profile: [RGB], body: RGB) -> [Span] {
        let reference = body.lab
        let norm = max(1, body.r * body.r + body.g * body.g + body.b * body.b)
        let signal: [Double] = profile.map { c in
            let k = (c.r * body.r + c.g * body.g + c.b * body.b) / norm
            let tint = c.delta(RGB(r: k * body.r, g: k * body.g, b: k * body.b))
            return min(c.lab.distance(to: reference), max(tint / 2.1, abs(c.light - body.light) * 0.28))
        }
        var result: [Span] = []
        var i = 0
        while i < width {
            guard signal[i] >= 9 else { i += 1; continue }
            var lo = i, hi = i, peak = signal[i]
            i += 1
            while i < width && i - hi <= 3 {
                if signal[i] >= 9 { hi = i; peak = max(peak, signal[i]) }
                i += 1
            }
            guard peak >= 11 else { continue }
            while signal[lo] < peak * 0.5 { lo += 1 }
            while signal[hi] < peak * 0.5 { hi -= 1 }
            if (3...32).contains(hi - lo + 1) { result.append(lo...hi) }
        }
        return result
    }

    /// Search a long empty margin for a shallow trough, relative to nearby
    /// ceramic on EACH row. Require a repeatable return to body brightness.
    private func faintEnd(_ spans: [Span], left: Bool) -> Span? {
        let space = left ? spans[0].lowerBound : width - 1 - spans[spans.count - 1].upperBound
        guard (48...94).contains(space) else { return nil }
        let pitch = spans.map { $0.count }.sorted()[spans.count / 2]
        let half = min(6, max(3, pitch / 4))
        let start = Int(Double(space) * 0.45), stop = Int(Double(space) * 0.81)
        let limit = min(26, start - half)
        func index(_ x: Int) -> Int { left ? x : width - 1 - x }
        let dips: [[Double]] = rows.map { row in
            let reference = (start...stop).map { row[index($0)].light }.sorted()[(stop - start) / 2]
            return (0...stop).map { reference - row[index($0)].light }
        }
        let curve = (0...stop).map { x in dips.map { $0[x] }.sorted()[rows.count / 2] }
        func mean(_ range: Span) -> Double { curve[range].reduce(0,+) / Double(range.count) }
        var location = half, best = 0.0
        var glint = half, strongest = 0.0
        for x in half...limit {
            let window = (x - half)...(x + half)
            let dip = mean(window)
            if dip > best { location = x; best = dip }
            // A metal stripe can be brighter than ceramic on one flank
            // and darker on the other. Measure the swing after subtracting
            // the neighboring body, so a continuous bright line cancels out.
            let offsets = dips.map { $0[window].sorted()[half] }.sorted()
            let bright = offsets[offsets.count / 8]
            let dark = offsets[offsets.count * 7 / 8]
            if bright < -22, dark > 15, dark - bright > strongest {
                glint = x
                strongest = dark - bright
            }
        }
        let core = (location - half)...(location + half)
        let support = dips.filter { row in row[core].sorted()[half] > 5 }.count
        let shoulder = location + 2 * half
        let trough = best >= 8 && support * 3 >= rows.count * 2 &&
            best - mean(shoulder...min(stop, shoulder + half)) > 4 &&
            (location <= half + 1 || best - mean(0...max(0, location - 2 * half)) > 4)
        if strongest > 52 {
            location = glint
        } else if !trough { return nil }
        let lo = max(0, location - pitch / 2), hi = location + pitch / 2
        return left ? lo...hi : (width - 1 - hi)...(width - 1 - lo)
    }

    private func span(for band: BandEstimate) -> Span? {
        guard let f = band.fraction else { return nil }
        let lo = max(0, Int((f.lowerBound * Double(width - 1)).rounded()))
        let hi = min(width - 1, Int((f.upperBound * Double(width - 1)).rounded()))
        return hi >= lo ? lo...hi : nil
    }

    private func fraction(_ range: Span) -> ClosedRange<Double> {
        let scale = Double(width - 1)
        return (Double(range.lowerBound) / scale)...(Double(range.upperBound) / scale)
    }

    private struct Strip {
        let values: [RGB]
        let lights: [Double]
        let baseline: Double
        let spread: Double
        let texture: [Double]
        let highlights: [Bool]

        init(_ grid: [[RGB]], _ span: Span) {
            let inset = span.count / 4
            let core = (span.lowerBound + inset)...(span.upperBound - inset)
            var rgb: [RGB] = [], texture: [Double] = []
            for row in grid {
                let stripe = Array(row[core])
                let middle = RGB.middle(stripe)
                rgb.append(middle)
                // Isolated bright flecks above both neighboring pixels.
                // Ignore edges, one-pixel stripes and gradual color ramps.
                var sparkle = 0.0
                if stripe.count >= 5 {
                    for i in 1..<(stripe.count - 1) {
                        let neighbors = max(stripe[i-1].light, stripe[i+1].light)
                        sparkle = max(sparkle, stripe[i].light - neighbors)
                    }
                }
                texture.append(sparkle)
            }
            let y = rgb.map(\.light)
            let sorted = y.sorted()
            let middle = sorted[sorted.count / 2]
            let lower = sorted[sorted.count / 5]
            let cutoff = middle + max(16, min(44, (middle - lower) * 1.6))
            self.values = rgb
            self.lights = y
            self.baseline = middle
            self.spread = sorted[sorted.count * 9 / 10] - sorted[sorted.count / 10]
            self.texture = texture
            self.highlights = y.map { $0 > cutoff }
        }
    }

    private struct Evidence {
        let diffuse: RGB
        let metallic: Double
        let shared: Bool
        let variation: Double
    }

    /// Mask reflections shared by other bands or their gaps. An isolated
    /// highlight has weight only when it persists over neighboring pixels.
    private func evidence(_ strip: Strip, votes: [Int], bodyVariation: Double,
                          span: Span) -> Evidence {
        var ordinary: [RGB] = []
        var peak = 0.0, edge = 0.0, warm = 0.0
        var run = 0, longest = 0, count = 0, flecks = 0
        var shared = false
        for i in rows.indices {
            let lo = max(0, i - 1), hi = min(rows.count - 1, i + 1)
            let common = votes[i] >= 2 || votes[lo] >= 3 || votes[hi] >= 3
            let color = strip.values[i]
            if common && strip.highlights[i] { shared = true }
            if !common && strip.texture[i] > 26 { flecks += 1 }
            if !common && strip.highlights[i] {
                run += 1
                count += 1
                longest = max(longest, run)
                let y = strip.lights[i]
                peak = max(peak, y - strip.baseline)
                edge = max(edge, y - min(strip.lights[lo], strip.lights[hi]))
                // Ignore clipped whites when testing the tint of a reflection.
                if color.high < 251 { warm = max(warm, min(1, (color.r - color.b) / 55)) }
            } else {
                run = 0
                if !common && !strip.highlights[i] { ordinary.append(color) }
            }
        }
        let diffuse = RGB.middle(ordinary.count >= rows.count / 3 ? ordinary : strip.values)
        let coverage = Double(count) / Double(rows.count)
        let resolved = Double(span.count) * length / Double(width) >= 4
        let localized = longest >= 2 && coverage < 0.42 && resolved
        let contrast = min(1, peak / 78)
        let sharpness = min(1, edge / 42)
        let excess = max(0, min(1, (strip.spread - bodyVariation - 12) / 55))
        let sparkle = resolved && flecks >= 2 ? min(1, Double(flecks) / 4) : 0
        var score = 0.14 * excess + 0.18 * sparkle
        if localized {
            score += 0.42 * contrast + 0.18 * sharpness + 0.08 * warm
        }
        return Evidence(diffuse: diffuse, metallic: min(1, score), shared: shared,
                        variation: strip.spread)
    }

    /// A common yellow cast in a photo can turn a blue stripe gray. Estimate
    /// it from multiple bright pixels only when the background agrees.
    private func blueGain(body: RGB) -> Double {
        guard body.r - body.b > 35, body.g - body.b > 30 else { return 1 }
        let pixels = rows.flatMap { $0 }
        let top = pixels.map(\.light).sorted()[pixels.count * 99 / 100]
        let bright = pixels.filter { $0.light >= top }
        let white = RGB.average(bright)
        guard white.light > 172, abs(white.r - white.g) < 24,
              white.g - white.b > 32, white.b > 110 else { return 1 }
        return min(1.5, (white.r + white.g) / (2 * white.b))
    }

    private func balancedColor(_ c: RGB, gain: Double) -> BandColor {
        if gain > 1 {
            if c.b > c.g + 17 && c.r > c.g && c.b > c.r + 10 { return .violet }
            if c.g > c.r + 14 && c.b > c.g + 4 { return .blue }
            if c.g > c.r + 14 && c.g > c.b + 9 { return .green }
            if c.r > 118, c.r - c.g > 40, abs(c.g - c.b) < c.chroma * 0.3 { return .red }
            if c.r > 145 && c.chroma > 56 && c.r > c.g && c.g > c.b {
                let hue = (c.g - c.b) / c.chroma
                if (0.29...0.55).contains(hue) { return .orange }
                if hue >= 0.79 { return .yellow }
            }
        }
        // In deep shadow, only use a dark colored band when its channels
        // clearly separate. Keep black for neutral shadows.
        if c.high < 90 && c.r > 32 && c.r > 2 * max(c.b, c.g) {
            return c.b > c.g + 8 ? .red : .brown
        }
        return ColorBandDetector.pigment(c, nearest: ColorBandDetector.nearestColor(to: c))
    }

    private struct Match {
        var band: BandEstimate
        let metal: BandColor
        let paint: BandColor
        let score: Double
        let reason: String
    }

    private func compare(band: BandEstimate, light: Evidence, color: RGB,
                         body: RGB, faint: Bool, prior: BandColor?, tolerance: Bool) -> Match? {
        let paint: BandColor
        let metal: BandColor
        let warm = color.r > 100 && color.r + 14 >= color.g && color.g - color.b > 15
        // A highlight used for white balance may itself be tinted.
        // Keep both readings available if the two estimates disagree
        // and a warm tint remains even after compensation.
        let raw = light.diffuse
        if prior == .gold && band.color == .silver && raw.b + 24 < color.b &&
            warm && raw.chroma > raw.high * 0.35 {
            return Match(band: band, metal: .gold, paint: .silver, score: 0.55,
                         reason: "Warm tint remains after lighting correction")
        }
        let amberReflection = tolerance && warm && color.b > 28 && color.g > 76 &&
            color.chroma < 0.76 * color.high && color.g - color.b > 0.28 * color.chroma &&
            (light.metallic >= 0.32 || light.variation >= 56)
        let coolReflection = body.b - body.r > 70 && color.b > color.g && color.g > color.r &&
            color.r > 0.60 * color.b && light.shared && light.variation > 40
        if warm && (faint || amberReflection || [.gold, .yellow].contains(band.color)) {
            metal = .gold
            paint = (amberReflection || faint) && band.color != .gold ? band.color : .yellow
        } else if coolReflection || (color.light > 94 && color.chroma < color.high * 0.22 &&
                                      [.silver, .white, .gray].contains(band.color)) {
            metal = .silver
            paint = color.light > 185 ? .white : .gray
        } else { return nil }

        let paintDistance = ColorBandDetector.distance(color, to: paint)
        let metalDistance = ColorBandDetector.distance(color, to: metal)
        let margin = max(-0.32, min(0.32, (paintDistance - metalDistance) / 75))
        var score = 0.5 + margin
        // A shared streak is no evidence of metal. Only independent,
        // spatially resolved structure can overturn a good diffuse match.
        if light.metallic > 0.20 {
            score += (light.metallic - 0.20) * 0.94
        } else if !faint && !coolReflection {
            score = band.color == metal ? max(0.54, score) : min(0.46, score)
        }
        if faint || coolReflection || amberReflection { score = max(0.57, score) }
        let reason: String
        if faint { reason = "Faint stripe beside a wide gap" }
        else if coolReflection { reason = "Cool reflection on a blue body" }
        else if amberReflection { reason = "Warm reflection in the tolerance band" }
        else if light.metallic > 0.38 { reason = "Local reflection or fine sparkle" }
        else if light.shared { reason = "Reflection shared with nearby bands" }
        else { reason = "Similar colors outside the highlight" }
        return Match(band: band, metal: metal, paint: paint, score: score, reason: reason)
    }

    /// Only consider a competing metal in a legal role. Evaluate both
    /// directions so a user can start from either end of a resistor.
    private func resolve(_ bands: [BandEstimate], _ matches: [Int: Match]) -> [BandEstimate] {
        let n = bands.count
        func allows(_ color: BandColor, _ index: Int) -> Bool {
            if index == 0 && color == .black { return false }
            return BandRole.at(index, total: n).allowedColors.contains(color)
        }
        func canRead(_ reverse: Bool) -> Bool {
            for i in bands.indices {
                let j = reverse ? n - 1 - i : i
                if allows(bands[i].color, j) { continue }
                guard let match = matches[i] else { return false }
                let plausible = (match.score > 0.36 && allows(match.metal, j)) ||
                                (match.score < 0.64 && allows(match.paint, j))
                if !plausible { return false }
            }
            return true
        }
        let forward = canRead(false), backward = canRead(true)
        var result = bands
        for (i, match) in matches {
            var score = match.score
            if !allows(match.metal, i) && !allows(match.metal, n - 1 - i) { continue }
            if forward != backward {
                let position = forward ? i : n - 1 - i
                if !allows(match.metal, position) {
                    if match.band.color != match.metal { continue }
                    if score >= 0.64 { continue }
                    score = min(0.42, score)
                } else if !allows(match.paint, position) && score > 0.36 {
                    score = max(0.58, score)
                }
            }
            let selected = score >= 0.5 ? match.metal : match.paint
            let alternate = selected == match.metal ? match.paint : match.metal
            let percent = Int((min(0.96, max(score, 1 - score)) * 100).rounded())
            let changed = selected != match.band.color
            let close = percent <= 76
            guard changed || close else { continue }
            let limit = close ? min(64, percent) : 76
            let confidence = min(limit, match.band.confidencePercent)
            let comparison = close ? BandComparison(primary: selected, alternate: alternate,
                                                     primaryPercent: percent, reason: match.reason) : nil
            result[i] = BandEstimate(color: selected, confidencePercent: confidence,
                                     sample: match.band.sample, fraction: match.band.fraction,
                                     comparison: comparison)
        }
        return result
    }

    func refine(_ initial: [BandEstimate], preferredCount: Int = 0, lockGeometry: Bool = false) -> [BandEstimate] {
        var spans = initial.compactMap { span(for: $0) }
        var recovered: Span?
        var replaced = false
        let body: RGB
        if lockGeometry {
            // Hover has already established the actual band boundaries and
            // transverse support. Never move or extend that match.
            guard spans.count == initial.count, (4...6).contains(spans.count) else { return initial }
            let gaps = zip(spans, spans.dropFirst()).map { ($0.upperBound + $1.lowerBound) / 2 }
            body = RGB.middle(gaps.map { rows[rows.count / 2][$0] })
        } else {
            let profile = (0..<width).map { x in RGB.middle(rows.map { $0[x] }) }
            body = ceramic(profile)
            var dense = regions(profile, body: body)
            if (3...4).contains(dense.count) {
                if let left = faintEnd(dense, left: true) {
                    recovered = left
                    dense.insert(left, at: 0)
                } else if let right = faintEnd(dense, left: false) {
                    recovered = right
                    dense.append(right)
                }
            }
            let countOK = (4...6).contains(dense.count) && (preferredCount == 0 || preferredCount == dense.count)
            if countOK {
                let separation = zip(dense, dense.dropFirst()).map {
                    ($1.lowerBound + $1.upperBound - $0.lowerBound - $0.upperBound) / 2
                }
                let continuous = separation.min()! >= 12 && separation.max()! <= 3 * separation.min()!
                let fullSpan = dense[0].lowerBound < 34 && dense[dense.count - 1].upperBound >= width - 34
                // Do not shorten an already valid code merely because its
                // last two bands are dim or similar.
                let colors = initial.map(\.color)
                let valid = ResistorDecoder.decode(colors) != nil ||
                            ResistorDecoder.decode(Array(colors.reversed())) != nil
                if continuous && fullSpan && (dense.count >= spans.count || !valid) {
                    replaced = dense.count != spans.count || recovered != nil || !valid
                    if replaced { spans = dense }
                }
            }
            if !replaced { recovered = nil }
        }

        guard (4...6).contains(spans.count) else { return initial }
        let strips = spans.map { Strip(rows, $0) }
        var gaps: [Strip] = []
        for (a, b) in zip(spans, spans.dropFirst()) where b.lowerBound - a.upperBound >= 4 {
            gaps.append(Strip(rows, (a.upperBound + 1)...(b.lowerBound - 1)))
        }
        guard !gaps.isEmpty else { return initial }
        let ambient = gaps.map(\.spread).sorted()[gaps.count / 2]
        var votes = [Int](repeating: 0, count: rows.count)
        for strip in strips + gaps {
            for i in rows.indices where strip.highlights[i] { votes[i] += 1 }
        }
        let gain = blueGain(body: body)
        var bands: [BandEstimate] = []
        var comparisons: [Int: Match] = [:]
        for i in spans.indices {
            let span = spans[i]
            let light = evidence(strips[i], votes: votes, bodyVariation: ambient, span: span)
            let rgb = light.diffuse
            let corrected = RGB(r: rgb.r, g: rgb.g, b: min(255, rgb.b * gain))
            let refit = replaced || gain > 1
            var band: BandEstimate
            if refit {
                let estimate = ColorBandDetector.classify(region: [rgb], contrast: rgb.lab.distance(to: body.lab),
                                                          size: span.count * 360 / width)
                let color = balancedColor(corrected, gain: gain)
                let limit = recovered == span ? 48 : (color == estimate.color ? 90 : 58)
                band = BandEstimate(color: color, confidencePercent: min(limit, estimate.confidence),
                                    sample: rgb, fraction: fraction(span))
            } else {
                band = initial[i]
                // Discard washed-out highlight rows when the hue of a
                // previously neutral-looking band is clear away from glare.
                if light.shared, let raw = band.sample, raw.light - rgb.light > 25,
                   raw.chroma < rgb.chroma, rgb.chroma > 60 {
                    let correctedColor = balancedColor(rgb, gain: 1)
                    band = BandEstimate(color: correctedColor, confidencePercent: min(band.confidencePercent, 60),
                                        sample: rgb, fraction: band.fraction)
                }
            }
            // The tolerance band is fourth for four bands and fifth
            // for five or six. Test both directions without moving the line.
            let tolerance = spans.count == 4 ? 3 : 4
            let possibleTolerance = i == tolerance || spans.count - 1 - i == tolerance
            let center = Double(span.lowerBound + span.upperBound) / (2 * Double(width - 1))
            let prior = initial.first { $0.fraction?.contains(center) == true }?.color
            if let match = compare(band: band, light: light, color: corrected,
                                   body: body, faint: recovered == span,
                                   prior: prior, tolerance: possibleTolerance) {
                comparisons[i] = match
            }
            bands.append(band)
        }
        return resolve(bands, comparisons)
    }
}
