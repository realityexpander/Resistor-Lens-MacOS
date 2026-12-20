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
                                lower: [BandColor]? = nil, thin: Bool = false,
                                washedCenter: Bool = false, ink: [BandColor: [UInt8]] = [:]) -> CGImage {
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
                if washedCenter && i == 1 && abs(y) <= 1 { return ceramic }
                return ink[bands[i]] ?? pigment(bands[i])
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

    // Optimized Swift strips precondition messages. Record each failure with
    // its source line before stopping the runner.
    private static func verify(_ ok: Bool, _ message: String = "", line: Int = #line) {
        if !ok { print("FAIL HoverDetectorTests.swift:\(line) \(message)") }
        precondition(ok)
    }

    private static func testLookAhead(_ result: HoverReading) {
        let other = HoverReading(bands: five.map { BandEstimate(color: $0, confidencePercent: 80) })!
        func candidate(_ length: Double, _ angle: Double, _ rank: Double, _ reading: HoverReading) -> RadarMatch {
            let axis = RadarAxis(angle: angle, length: length, halfWidth: 13, offset: .zero)
            return RadarMatch(result: reading, axis: axis, rank: rank)
        }
        let early = candidate(100, 0, 90, result)
        let better = candidate(112, .pi / 2, 94, other)
        let beyond = candidate(121, .pi, 99, result)
        let order = RadarMatch.schedule([beyond, early, better], radius: 140)
        verify(order.count == 3 && order[0].result.colors == five && order[0].confirmationRadius == 120)
        verify(order[1].axis.angle == 0 && order[2].confirmationRadius == 140)
        verify(order[1].arrival(speed: 30) >= order[0].arrival(speed: 30))
        verify(abs(order[0].arrival(speed: 30) - 4.025) < 0.0001)
        let capped = RadarMatch.schedule([early, better, beyond], radius: 105)
        verify(capped.count == 1 && capped[0].confirmationRadius == 105)
        let stable = [-0.03, 0, 0.03].map { candidate(110, $0, 83, other) }
        let group = RadarMatch.schedule([early] + stable, radius: 150)
        verify(group.count == 1 && group[0].agreements == 3 && group[0].result.colors == five)
        verify(group[0].result.confidence == 80, "Agreement must never inflate confidence")
        let minority = [candidate(105, -0.065, 89, result), candidate(108, 0.065, 89, result)]
        let contested = RadarMatch.schedule(stable + minority, radius: 150)
        verify(contested.count == 1 && contested[0].result.colors == five && contested[0].agreements == 3)
        let weak = [-0.08, -0.04, 0.04, 0.08].map { candidate(110, $0, 67, other) }
        verify(RadarMatch.schedule(weak + [early], radius: 150).first?.result.colors == four)
        let isolated = RadarMatch.schedule([early, candidate(110, .pi, 83, other)], radius: 150)
        verify(isolated.first?.result.colors == four)
        let split = RadarMatch.schedule([early, candidate(115, .pi, 90, result)], radius: 150)
        verify(split.count == 2 && split.allSatisfy { $0.agreements == 1 })
        verify(RadarMatch.schedule([], radius: 150).isEmpty)
        print("PASS fixed 20% window, stable over isolated, no chaining, radius cap, distinct Space stops and timing")
    }

    @MainActor static func main() async {
        setbuf(stdout, nil) // Preserve test output even if a subsequent assertion traps.
        func scored(_ last: Int) -> HoverReading? {
            HoverReading(bands: zip(four, [60, 60, 60, last]).map {
                BandEstimate(color: $0, confidencePercent: $1)
            })
        }
        verify(scored(59) == nil && scored(60) == nil)
        verify(scored(61)?.confidence == 60.25)
        verify(HoverReading(bands: Array(repeating: BandEstimate(color: .gold, confidencePercent: 95),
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
        let shadedBands: [BandColor] = [.yellow, .violet, .orange, .gold]
        let dim = fixture(shadedBands, ink: [.yellow: [185,174,50,255], .orange: [182,102,43,255],
                                              .gold: [170,130,46,255]])
        let dimResult = scan(dim)
        verify(dimResult?.colors == shadedBands, "Shaded inks: \(String(describing: dimResult?.colors))")
        verify(scan(fixture(four, ink: [.violet: [135,171,198,255]])) == nil)
        print("PASS full hover scan distinguishes shaded yellow, orange, gold and missing paint")

        let horizontal = fixture(four)
        var orientationFailures = 0
        func expect(_ result: HoverReading?, _ expected: [BandColor], _ name: String) {
            let actual = result?.colors.map(\.rawValue) ?? []
            if result?.colors != expected || result?.reading != ResistorDecoder.decode(expected) {
                print("FAIL \(name) expected \(expected.map(\.rawValue)) got \(actual) score \(result?.confidence ?? 0)")
                orientationFailures += 1
            }
        }
        for level in 0...2 { expect(scan(horizontal, level), four, "horizontal level \(level)") }
        expect(scan(fixture(Array(four.reversed()))), four, "reversed")
        expect(scan(fixture(five, degrees: 90), at: CGPoint(x: 140, y: 28)), five, "vertical")
        let diagonal = matches(fixture(six, degrees: 30), at: CGPoint(x: 43, y: 84))
        expect(diagonal.first?.result, six, "diagonal \(diagonal.map { $0.axis })")
        if orientationFailures > 0 {
            for (pattern, angle) in [(four, 0.0), (five, 90.0), (six, 30.0)] {
                let frame = fixture(pattern, degrees: angle)
                for i in [84.0, 90.0] {
                    let x = i * cos(angle * .pi / 180), y = i * sin(angle * .pi / 180)
                    let measurement = ColorBandDetector.detect(image: frame,
                        pixelStart: CGPoint(x: 140 - x, y: 140 - y), pixelEnd: CGPoint(x: 140 + x, y: 140 + y))
                    let labels = measurement.bands.map { "\($0.color.rawValue) \($0.confidencePercent)%" }
                    print("Direct scan \(angle)° half width \(i): \(labels)")
                }
            }
        } else {
            print("PASS 4/5/6 bands, all sensitivities, reverse, vertical and diagonal")
        }
        verify(orientationFailures == 0)

        verify(scan(fixture([])) == nil)
        verify(scan(fixture(Array(four.prefix(3)))) == nil)
        verify(scan(fixture(six + [.brown])) == nil)
        verify(scan(fixture(four, thin: true)) == nil)
        verify(scan(horizontal, at: CGPoint(x: 5, y: 5)) == nil)
        print("PASS blank, incomplete, excess, thin and distant patterns stay hidden")

        let hits = matches(horizontal, at: left)
        verify(hits.count == 1 && hits[0].result.colors == four, "Duplicate angular probes")
        let hit = hits[0]
        verify(hit.result.measuredBands == 4 && hit.agreements >= 3, "Expected 2D consensus")
        let native = HoverDetector.matches(image: horizontal, cursor: CGPoint(x: 14, y: 70), sensitivity: 1,
                                           radius: 125, threshold: 60, pixelScale: 2)
        verify(native.count == 1 && native[0].result.colors == four && native[0].result.measuredBands == 4)
        verify(abs(native[0].distance - 112) < 2 && native[0].confirmationRadius <= 125)
        let washed = fixture(four, washedCenter: true)
        let jitteredCenter = HoverDetector.matches(image: horizontal, cursor: left, sensitivity: 1,
                                                  radius: 250, threshold: 60, jitter: 15)
        verify(jitteredCenter.first?.offset == .zero && jitteredCenter.first?.result.colors == four,
               "Jitter changed a stable reading centered on the cursor")
        let manual = ColorBandDetector.detect(image: washed, pixelStart: CGPoint(x: 50, y: 140),
                                              pixelEnd: CGPoint(x: 230, y: 140))
        let recovered = scan(washed)
        verify(recovered?.colors == four && recovered?.colors == manual.bands.map(\.color))
        verify(recovered?.measuredBands == 4)
        print("PASS manual and hover 2D measurements, neighboring-ray consensus, obscured stripe and Retina geometry")
        testLookAhead(hit.result)
        var sweep = RadarSweep(start: 1)
        let spin = 2 * Double.pi
        verify(sweep.angle(at: 1.1, spin: spin) > sweep.angle(at: 1, spin: spin))
        sweep.pause(on: hit, at: left)
        verify(sweep.hold?.point == left)
        verify(sweep.angle(at: 10, spin: spin) == hit.angle)
        verify(sweep.angle(at: 600, spin: spin) == hit.angle)
        sweep.resume(at: 600)
        verify(sweep.hold == nil && sweep.angle(at: 600, spin: spin) == hit.angle)
        verify(abs(sweep.angle(at: 600.25, spin: spin) - hit.angle - .pi / 2) < 0.0001)
        print("PASS cursor freezes on a match and resumes from the same angle after a long pause")
        verify(abs(hit.length - 224) < 3 && abs(hit.halfWidth - 27) < 4, "Barrel geometry")
        verify(scan(horizontal, at: CGPoint(x: 252, y: 140))?.colors == four, "Reverse endpoint")
        verify(matches(horizontal, at: center).isEmpty, "Center is not an endpoint")
        verify(matches(horizontal, at: left, radius: 150).isEmpty, "Outside search radius")
        verify(matches(horizontal, at: left, threshold: 100).isEmpty, "Configurable threshold")
        let arrival = hit.arrival(speed: 30)
        verify(hit.confirmationRadius == 250)
        verify(abs(arrival - (250.0 / 30 + 0.025)) < 0.0001)
        let display = CGRect(x: -1280, y: -80, width: 1280, height: 800)
        for x: CGFloat in [-1279, -640, -1] {
            for y: CGFloat in [-79, 320, 719] {
                let p = CGPoint(x: x, y: y)
                for degrees in stride(from: 0, to: 360, by: 15) {
                    let axis = RadarAxis(angle: Double(degrees) * .pi / 180, length: 224, halfWidth: 27, offset: .zero)
                    let sample = RadarMatch(result: hit.result, axis: axis, rank: 1)
                    let frame = sample.placement(at: p, size: CGSize(width: 300, height: 160), in: display)!
                    verify(display.contains(frame))
                    verify(!sample.protectedArea(at: p).insetBy(dx: 1, dy: 1).intersects(frame))
                }
            }
        }
        print("PASS endpoint-only radar, radius, deduplication, timing, geometry, 216 card positions")
        verify(HoverDetector.offsets(jitter: 0) == [.zero])
        for _ in 0..<10 {
            let points = HoverDetector.offsets(jitter: 15)
            verify(points.first == .zero && points.count == 17)
            verify(points.allSatisfy { hypot($0.x, $0.y) <= 15.0001 })
        }
        let displaced = CGPoint(x: 28, y: 155)
        let unassisted = matches(horizontal, at: displaced)
        verify(unassisted.isEmpty, "Unassisted tip must miss this fixture \(unassisted.map { $0.axis })")
        let started = ProcessInfo.processInfo.systemUptime
        let corrected = HoverDetector.matches(image: horizontal, cursor: displaced,
            sensitivity: 1, radius: 250, threshold: 60, jitter: 15)
        verify(corrected.count == 1 && corrected[0].result.colors == four, "Recover 15 px offset")
        let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1_000
        print("Hover benchmark: \(Int(milliseconds.rounded())) ms for 250 px radius, 15 px jitter, balanced")
        let aligned = corrected[0]
        verify(aligned.offset.y < -9 && aligned.distance <= 250)
        let correctedEnd = CGPoint(x: displaced.x + aligned.offset.x + cos(aligned.angle) * aligned.length,
                                   y: displaced.y - aligned.offset.y - sin(aligned.angle) * aligned.length)
        verify(aligned.protectedArea(at: displaced).contains(correctedEnd))
        let tooSmall = HoverDetector.matches(image: horizontal, cursor: displaced,
            sensitivity: 1, radius: 150, threshold: 60, jitter: 15)
        verify(tooSmall.isEmpty, "Jitter must not exceed the selected radius")
        print("PASS bounded jitter, recovery at 15 px, deduplication, protected geometry and radius limit")
        let double = fixture(four, lower: five)
        verify(matches(double, at: left).isEmpty, "Ignore parallel resistors off the cursor axis")
        verify(scan(double, at: CGPoint(x: 28, y: 100))?.colors == four)
        let crop = CapturedResistorCrop(image: double, scanStartX: 0.2, scanEndX: 0.8)
        let upper = ScanLine(start: CGPoint(x: 56, y: 100), end: CGPoint(x: 224, y: 100))
        let lower = ScanLine(start: CGPoint(x: 56, y: 180), end: CGPoint(x: 224, y: 180))
        verify(crop.detect(upper).bands.map(\.color) == four)
        verify(crop.detect(lower).bands.map(\.color) == five)
        verify(crop.detect(lower.reversed).bands.map(\.color) == Array(five.reversed()))
        verify(crop.detect(ScanLine(start: .zero, end: CGPoint(x: 10, y: 0))).bands.isEmpty)
        let screen = CGRect(x: -140, y: 50, width: 140, height: 140)
        let rotated = ResistorCrop.make(image: double, screenFrame: screen,
                                         from: CGPoint(x: -112, y: 140), to: CGPoint(x: -28, y: 140))!
        verify(rotated.detect(rotated.originalLine).bands.map(\.color) == four)
        print("PASS editable endpoints, reversed pixels, short lines and nonzero Retina screen origin")
        let map = MagnifierTransform(imageSize: crop.pixelSize, viewport: CGSize(width: 340, height: 150),
                                      zoom: 2, pan: CGSize(width: 12, height: -6))
        let pixel = CGPoint(x: 152, y: 100)
        let rgb = crop.sample(at: map.pixel(map.position(pixel)))!
        verify(ColorBandDetector.nearestColor(to: rgb) == .red)
        verify(rgb.hex == "#D22326")
        verify(crop.sample(at: CGPoint(x: -1, y: 100)) == nil)
        let read = crop.detect(upper)
        verify(read.bands[2].sample?.hex == rgb.hex)
        verify(read.bands[2].fraction?.contains(upper.fraction(at: pixel)!) == true)
        print("PASS cached scan pixels, zoom and pan, color name, hex, band sample and location")

        let domain = "RadarTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        _ = NSApplication.shared
        verify(settings.showDetections)
        settings.showDetections = false
        verify(!AppSettings(defaults: defaults).showDetections)
        settings.showDetections = true
        verify(AppSettings(defaults: defaults).showDetections)
        print("PASS Show Detections defaults on and remembers both off and on")
        ManualRegionTests.run(settings: settings)
        SpecularTests.run(settings: settings)
        ManualTests.run(settings: settings, sixBand: fixture(six), repeated: fixture(five),
                        ambiguous: fixture([.brown, .black, .red, .brown]))
        let panel = SettingsView(settings: settings, registerShortcut: { _, _ in nil },
                                 recordingChanged: { _ in }).makePanel()
        verify(panel.styleMask.contains(.resizable))
        verify(panel.contentMinSize.height < 730 && panel.contentMaxSize.height > 900)
        for height: CGFloat in [450, 650] {
            panel.setContentSize(NSSize(width: 620, height: height))
            panel.contentView?.layoutSubtreeIfNeeded()
            verify(panel.contentView?.bounds.size == NSSize(width: 620, height: height))
        }
        panel.close()
        print("PASS Settings panel allows taller layouts and resizes its content vertically")
        // Limit actual system hotkey registration to the isolated macOS build runner.
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
            let keys = GlobalHotKey { _ in }
            let other = GlobalHotKey { _ in }
            for modifiers in [false, true] {
                verify(keys.enableSpace(true, holdingModifiers: modifiers))
                keys.enableSpace(false)
                verify(other.enableSpace(true, holdingModifiers: modifiers))
                other.suspend()
            }
            print("PASS temporary Space registration and release in normal and modifier-hold modes")
        }
        verify(settings.radarJitter == 15)
        settings.radarJitter = 0
        verify(AppSettings(defaults: defaults).radarJitter == 0)
        let state = ResultState(detection: read, crop: crop, speechSettings: settings)
        state.remeasure(upper)
        verify(state.reading?.ohms == 4700)
        ColorInspectionTests.run(state: state, crop: crop, samplePoint: pixel)
        verify(state.bandRole(at: pixel) == .multiplier)
        state.setColor(.green, at: 2)
        verify(state.entries[2].sample?.hex == rgb.hex && state.currentColors[2] == .green)
        let editedColors = state.currentColors
        state.reverse()
        verify(state.scanLine == upper.reversed && state.currentColors == Array(editedColors.reversed()))
        verify(state.entries[1].manuallyEdited)
        verify(state.entries[1].sample?.hex == rgb.hex && state.bandRole(at: pixel) == .digit(2))
        state.reverse()
        verify(state.scanLine == upper && state.currentColors == editedColors)
        print("PASS flipping twice restores endpoints, band order, samples and manual corrections")
        state.preview(lower)
        for _ in 0..<100 {
            if state.scanLine == lower { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        verify(state.bandCount == 5 && state.reading?.ohms == 10_000, "Preview before release")
        state.cancelPreview()
        verify(state.scanLine == upper && state.currentColors[2] == .green)
        state.preview(lower)
        state.remeasure(upper.reversed)
        try? await Task.sleep(nanoseconds: 60_000_000)
        verify(state.currentColors == Array(four.reversed()), "Cancelled preview overwrote release")
        print("PASS live drag, cancel and final commit, manual swatch preservation, reversed band roles")
        let cursor = ResistorPointer.manual
        verify(cursor.hotSpot == CGPoint(x: 7, y: 7))
        let area = CGRect(x: 0, y: 0, width: 800, height: 600)
        for x: CGFloat in [0, 400, 799] {
            for y: CGFloat in [0, 300, 599] {
                let point = CGPoint(x: x, y: y)
                let badge = SelectionOverlay.startBadge(at: point, in: area)
                verify(area.contains(badge) && !badge.contains(point))
                let rect = SelectionOverlay.pointerRect(at: point)
                verify(rect.minX + cursor.hotSpot.x == x && rect.maxY - cursor.hotSpot.y == y)
            }
        }
        print("PASS numbered start badge stays on screen and pointer hotspot follows the selected pixel")
        let rect = SelectionOverlay.pointerRect(at: CGPoint(x: 7, y: 31))
        let rendered = NSImage(size: cursor.image.size, flipped: false) { _ in
            cursor.image.draw(in: rect)
            return true
        }
        let cursorImage = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let bitmap = ImagePixels(image: cursorImage)!
        var yellow = 0
        for row in (bitmap.height / 2)..<bitmap.height {
            for column in (bitmap.width / 2)..<bitmap.width {
                let sample = bitmap.color(x: column, y: row)
                if sample.r > 180 && sample.g > 130 && sample.b < 80 { yellow += 1 }
            }
        }
        verify(yellow > 10, "The 45-degree yellow resistor must extend down and right")
        print("PASS manual resistor cursor image and upper-left hotspot")
    }
}
