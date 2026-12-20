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

    @MainActor static func main() async {
        setbuf(stdout, nil) // Preserve test output even if a subsequent assertion traps.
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
        var sweep = RadarSweep(start: 1)
        let spin = 2 * Double.pi
        precondition(sweep.angle(at: 1.1, spin: spin) > sweep.angle(at: 1, spin: spin))
        sweep.pause(on: hit, at: left)
        precondition(sweep.hold?.point == left)
        precondition(sweep.angle(at: 10, spin: spin) == hit.angle)
        precondition(sweep.angle(at: 600, spin: spin) == hit.angle)
        sweep.resume(at: 600)
        precondition(sweep.hold == nil && sweep.angle(at: 600, spin: spin) == hit.angle)
        precondition(abs(sweep.angle(at: 600.25, spin: spin) - hit.angle - .pi / 2) < 0.0001)
        print("PASS cursor freezes on a match and resumes from the same angle after a long pause")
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
        precondition(HoverDetector.offsets(jitter: 0) == [.zero])
        for _ in 0..<10 {
            let points = HoverDetector.offsets(jitter: 15)
            precondition(points.first == .zero && points.count == 17)
            precondition(points.allSatisfy { hypot($0.x, $0.y) <= 15.0001 })
        }
        let displaced = CGPoint(x: 28, y: 155)
        precondition(matches(horizontal, at: displaced).isEmpty, "Unassisted tip must miss this fixture")
        let corrected = HoverDetector.matches(image: horizontal, cursor: displaced,
            sensitivity: 1, radius: 250, threshold: 60, jitter: 15)
        precondition(corrected.count == 1 && corrected[0].result.colors == four, "Recover 15 px offset")
        let aligned = corrected[0]
        precondition(aligned.offset.y < -9 && aligned.distance <= 250)
        let correctedEnd = CGPoint(x: displaced.x + aligned.offset.x + cos(aligned.angle) * aligned.length,
                                   y: displaced.y - aligned.offset.y - sin(aligned.angle) * aligned.length)
        precondition(aligned.protectedArea(at: displaced).contains(correctedEnd))
        let tooSmall = HoverDetector.matches(image: horizontal, cursor: displaced,
            sensitivity: 1, radius: 150, threshold: 60, jitter: 15)
        precondition(tooSmall.isEmpty, "Jitter must not exceed the selected radius")
        print("PASS bounded jitter, recovery at 15 px, deduplication, protected geometry and radius limit")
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
        let map = MagnifierTransform(imageSize: crop.pixelSize, viewport: CGSize(width: 340, height: 150),
                                      zoom: 2, pan: CGSize(width: 12, height: -6))
        let pixel = CGPoint(x: 152, y: 100)
        let rgb = crop.sample(at: map.pixel(map.position(pixel)))!
        precondition(ColorBandDetector.nearestColor(to: rgb) == .red)
        precondition(rgb.hex == "#D22326")
        precondition(crop.sample(at: CGPoint(x: -1, y: 100)) == nil)
        let read = crop.detect(upper)
        precondition(read.bands[2].sample?.hex == rgb.hex)
        precondition(read.bands[2].fraction?.contains(upper.fraction(at: pixel)!) == true)
        print("PASS cached scan pixels, zoom and pan, color name, hex, band sample and location")

        let domain = "RadarTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        _ = NSApplication.shared
        precondition(settings.showDetections)
        settings.showDetections = false
        precondition(!AppSettings(defaults: defaults).showDetections)
        settings.showDetections = true
        precondition(AppSettings(defaults: defaults).showDetections)
        print("PASS Show Detections defaults on and remembers both off and on")
        ManualRegionTests.run(settings: settings)
        SpecularTests.run(settings: settings)
        ManualTests.run(settings: settings, sixBand: fixture(six), repeated: fixture(five),
                        ambiguous: fixture([.brown, .black, .red, .brown]))
        let panel = SettingsView(settings: settings, registerShortcut: { _, _ in nil },
                                 recordingChanged: { _ in }).makePanel()
        precondition(panel.styleMask.contains(.resizable))
        precondition(panel.contentMinSize.height < 730 && panel.contentMaxSize.height > 900)
        for height: CGFloat in [450, 650] {
            panel.setContentSize(NSSize(width: 620, height: height))
            panel.contentView?.layoutSubtreeIfNeeded()
            precondition(panel.contentView?.bounds.size == NSSize(width: 620, height: height))
        }
        panel.close()
        print("PASS Settings panel allows taller layouts and resizes its content vertically")
        // Limit actual system hotkey registration to the isolated macOS build runner.
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
            let keys = GlobalHotKey { _ in }
            let other = GlobalHotKey { _ in }
            for modifiers in [false, true] {
                precondition(keys.enableSpace(true, holdingModifiers: modifiers))
                keys.enableSpace(false)
                precondition(other.enableSpace(true, holdingModifiers: modifiers))
                other.suspend()
            }
            print("PASS temporary Space registration and release in normal and modifier-hold modes")
        }
        precondition(settings.radarJitter == 15)
        settings.radarJitter = 0
        precondition(AppSettings(defaults: defaults).radarJitter == 0)
        let state = ResultState(detection: read, crop: crop, speechSettings: settings)
        state.remeasure(upper)
        precondition(state.reading?.ohms == 4700)
        ColorInspectionTests.run(state: state, crop: crop, samplePoint: pixel)
        precondition(state.bandRole(at: pixel) == .multiplier)
        state.setColor(.green, at: 2)
        precondition(state.entries[2].sample?.hex == rgb.hex && state.currentColors[2] == .green)
        let editedColors = state.currentColors
        state.reverse()
        precondition(state.scanLine == upper.reversed && state.currentColors == Array(editedColors.reversed()))
        precondition(state.entries[1].manuallyEdited)
        precondition(state.entries[1].sample?.hex == rgb.hex && state.bandRole(at: pixel) == .digit(2))
        state.reverse()
        precondition(state.scanLine == upper && state.currentColors == editedColors)
        print("PASS flipping twice restores endpoints, band order, samples and manual corrections")
        state.preview(lower)
        for _ in 0..<100 {
            if state.scanLine == lower { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(state.bandCount == 5 && state.reading?.ohms == 10_000, "Preview before release")
        state.cancelPreview()
        precondition(state.scanLine == upper && state.currentColors[2] == .green)
        state.preview(lower)
        state.remeasure(upper.reversed)
        try? await Task.sleep(nanoseconds: 60_000_000)
        precondition(state.currentColors == Array(four.reversed()), "Cancelled preview overwrote release")
        print("PASS live drag, cancel and final commit, manual swatch preservation, reversed band roles")
        let cursor = ResistorPointer.manual
        precondition(cursor.hotSpot == CGPoint(x: 7, y: 7))
        let area = CGRect(x: 0, y: 0, width: 800, height: 600)
        for x: CGFloat in [0, 400, 799] {
            for y: CGFloat in [0, 300, 599] {
                let point = CGPoint(x: x, y: y)
                let badge = SelectionOverlay.startBadge(at: point, in: area)
                precondition(area.contains(badge) && !badge.contains(point))
                let rect = SelectionOverlay.pointerRect(at: point)
                precondition(rect.minX + cursor.hotSpot.x == x && rect.maxY - cursor.hotSpot.y == y)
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
        precondition(yellow > 10, "The 45-degree yellow resistor must extend down and right")
        print("PASS manual resistor cursor image and upper-left hotspot")
    }
}
