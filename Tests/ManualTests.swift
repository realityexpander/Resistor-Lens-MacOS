import AppKit
import SwiftUI

@MainActor
enum ManualTests {
    // Reconstruct only the sampled RGB profiles. The cursor, endpoint labels,
    // cyan line and screenshot UI are deliberately absent from these pixels.
    private static func reportedCapture() -> CapturedResistorCrop {
        let file = try! String(contentsOfFile: "Fixtures/manual_four_band_profiles.txt", encoding: .utf8)
        var rows: [Int: [[UInt8]]] = [:]
        for line in file.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: " ")
            let row = Int(fields[0])!
            rows[row] = fields.dropFirst().map { field in
                let value = Int(field, radix: 16)!
                return [UInt8(value >> 16), UInt8((value >> 8) & 255), UInt8(value & 255), 255]
            }
        }
        let indices = rows.keys.sorted()
        let width = 342, height = 300
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            let closest = indices.min { abs($0 - y) < abs($1 - y) }!
            let profile = rows[closest]!
            for x in 0..<width {
                let i = min(profile.count - 1, max(0, (x - 10 + 1) / 3))
                pixels += (150...274).contains(y) ? profile[i] : [245, 245, 245, 255]
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                       CGBitmapInfo.byteOrder32Big.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return CapturedResistorCrop(image: image, scanStartX: 10.0 / 342, scanEndX: 331.0 / 342)
    }

    static func run(settings: AppSettings, sixBand: CGImage, repeated: CGImage, ambiguous: CGImage) {
        var failures = 0
        func check(_ ok: Bool, _ message: String = "", line: Int = #line) {
            if !ok {
                print("FAIL ManualTests.swift:\(line) \(message)")
                failures += 1
            }
        }
        defer { precondition(failures == 0, "Manual capture regression") }

        // Approximate RGB from the v21 "Gold, Red, Red, Gold" sampled swatches.
        // Both orders need a new leading digit. Brown is closer than Gray.
        let samples = [
            BandEstimate(color: .gold, confidencePercent: 65, sample: RGB(r: 123, g: 124, b: 60)),
            BandEstimate(color: .red, confidencePercent: 58, sample: RGB(r: 118, g: 56, b: 47)),
            BandEstimate(color: .red, confidencePercent: 85, sample: RGB(r: 195, g: 16, b: 38)),
            BandEstimate(color: .gold, confidencePercent: 48, sample: RGB(r: 118, g: 78, b: 55))
        ]
        let adjusted = ResultState(detection: DetectionResult(bands: samples, note: ""), speechSettings: settings)
        check(adjusted.activeDirection == .backward && adjusted.reading?.ohms == 1_200)
        let hover = HoverReading(bands: samples)
        check(hover?.adjustments == 1 && hover?.reading == adjusted.reading && hover?.colors == adjusted.displayColors)
        check(hover?.confidence == 64 && HoverReading(bands: samples, threshold: 64) == nil)
        check(HoverReading(bands: Array(samples.reversed()))?.colors == adjusted.displayColors)
        if failures == 0 { print("PASS hover uses manual role correction, direction and strict measured confidence") }
        check(adjusted.reading?.tolerancePercent == 5 && adjusted.reading(in: .forward)?.ohms == 8_200)
        check(adjusted.displayColors == [.brown, .red, .red, .gold])
        check(adjusted.currentColors == [.gold, .red, .red, .gold])
        let first = adjusted.interpretation(.backward).bands[0]
        check(first.sample == samples[3].sample && first.detectedColor == .gold)
        check(first.adjustmentDistance != nil && first.confidencePercent == 48)
        check(adjusted.bandsNeedingReview(threshold: 1) == 1 && adjusted.manuallyCorrectedBands == 0)
        adjusted.selectDirection(.forward)
        check(adjusted.displayColors == [.gray, .red, .red, .gold])
        adjusted.openBandMenu(1)
        check(adjusted.bandMenu?.current == .gray)
        adjusted.chooseBandColor(.green)
        check(adjusted.reading?.ohms == 5_200 && adjusted.interpretation(.forward).adjustments.isEmpty)
        check(adjusted.entries[0].sample == samples[0].sample && adjusted.manuallyCorrectedBands == 1)
        let black = BandEntry(BandEstimate(color: .black, confidencePercent: 93, sample: RGB(r: 20, g: 18, b: 19)))
        check((black.fitted(for: .digit(1)).color.digit ?? 0) > 0)
        check(black.fitted(for: .digit(2)).color == .black)
        let orange = BandEntry(BandEstimate(color: .orange, confidencePercent: 88, sample: RGB(r: 218, g: 88, b: 6)))
        let tolerance = orange.fitted(for: .tolerance)
        check(tolerance.color.tolerance != nil && tolerance.color != .none && tolerance.needsReview(75))
        let silver = BandEntry(BandEstimate(color: .silver, confidencePercent: 90, sample: RGB(r: 144, g: 141, b: 146)))
        check(silver.fitted(for: .multiplier).color == .silver)
        check(silver.fitted(for: .digit(3)).color.digit != nil)
        check(BandEntry(samples[0]).fitted(for: .temperature).color.ppmPerKelvin != nil)
        check(BandEntry(nil).fitted(for: .digit(1)).color == .unknown)
        check(BandEntry(BandEstimate(color: .gold, confidencePercent: 50)).fitted(for: .digit(1)).color == .gold)
        if failures == 0 { print("PASS manual position matching, dual Gold sample (1200/8200 ohms), original samples and overrides") }

        let report = reportedCapture()
        let expected: [BandColor] = [.gold, .red, .black, .red]
        for y in [163, 181, 202, 220, 235, 266] {
            let line = ScanLine(start: CGPoint(x: 10, y: y), end: CGPoint(x: 331, y: y == 163 ? y + 3 : y))
            for path in [line, line.reversed] {
                let result = report.detect(path)
                let colors = result.bands.map(\.color)
                let detail = "y=\(y) \(colors.map(\.rawValue)) \(result.bands.compactMap { $0.sample?.hex })"
                check(colors.count == 4, detail)
                check(colors == (path == line ? expected : Array(expected.reversed())), detail)
                let model = ResultState(detection: result, crop: report, speechSettings: settings)
                check(model.reading?.ohms == 2_000 && model.reading?.tolerancePercent == 5, detail)
                check(model.activeDirection == (path == line ? .backward : .forward), detail)
                let other = model.interpretation(path == line ? .forward : .backward)
                check(other.reading != nil && other.adjustments.count == 1, detail)
                check(other.bands[0].color.digit != nil && other.bands[0].detectedColor == .gold, detail)
            }
        }
        // A requested count is a constraint, not permission to invent colors.
        let center = ScanLine(start: CGPoint(x: 10, y: 220), end: CGPoint(x: 331, y: 220))
        let forced = report.detect(center, preferredCount: 6)
        check(forced.bands.count == 4)
        let model = ResultState(detection: forced, crop: report, preferredBandCount: 6, speechSettings: settings)
        model.remeasure(center)
        check(model.reading == nil && model.entries[5].confidencePercent == nil)
        check(model.issue(in: .forward).contains("Found 4 of 6 bands"))
        model.selectCount(0)
        check(model.bandCount == 4 && model.currentColors == expected && model.activeDirection == .backward)
        let gold = CGPoint(x: 39, y: 220)
        check(model.bandRole(at: gold, in: model.activeDirection) == .tolerance)
        model.reverse()
        check(model.activeDirection == .forward && model.reading?.ohms == 2_000)
        check(model.scanLine == center.reversed)
        let blank = ScanLine(start: CGPoint(x: 10, y: 60), end: CGPoint(x: 331, y: 60))
        check(report.detect(blank).bands.isEmpty)
        if failures == 0 { print("PASS manual four-as-six regression: six heights, both directions, glare, blank line, missing bands") }

        func make(_ image: CGImage) -> ResultState {
            let crop = CapturedResistorCrop(image: image, scanStartX: 0.2, scanEndX: 0.8)
            let detection = crop.detect(crop.originalLine)
            return ResultState(detection: detection, crop: crop, speechSettings: settings)
        }
        let both = make(ambiguous)
        check(both.reading(in: .forward)?.ohms == 1000 && both.reading(in: .backward)?.ohms == 12)
        let endpoints = both.scanLine
        both.selectDirection(.backward)
        check(both.scanLine == endpoints && both.reading?.ohms == 12)
        check(both.displayColors == [.brown, .red, .black, .brown])
        both.setColor(.orange, at: 2)
        check(both.reading(in: .forward)?.ohms == 10_000 && both.reading?.ohms == 13)
        both.setColor(.gold, at: 3)
        check(both.activeDirection == .forward && both.reading(in: .backward) == nil)
        both.selectDirection(.backward)
        check(both.activeDirection == .forward && both.reading?.ohms == 10_000)
        both.setColor(.brown, at: 3)
        check(both.activeDirection == .backward)
        if failures == 0 { print("PASS manual dual readings, selection, overrides and invalid directions") }

        let five = make(repeated)
        check(five.currentColors == HoverDetectorTests.five && five.reading?.ohms == 10_000)
        five.setColor(.silver, at: 4)
        five.selectCount(4)
        check(five.currentColors.last == .silver && five.entries[3].manuallyEdited)
        check(five.entries[3].fraction?.contains(1) == true)
        five.selectCount(0)
        check(five.bandCount == 5 && five.entries[4].manuallyEdited)
        let six = make(sixBand)
        check(six.currentColors == HoverDetectorTests.six && six.reading?.ppmPerKelvin == 50)
        for n in [4, 5, 6, 0] {
            six.selectCount(n)
            check(six.bandCount == (n == 0 ? 6 : n))
            check(six.entries[0].fraction?.contains(0) == true)
            check(six.entries[six.bandCount - 1].fraction?.contains(1) == true,
                  "Lost final stripe at count \(n): \(six.currentColors)")
        }
        check(six.currentColors == HoverDetectorTests.six)
        if failures == 0 { print("PASS manual genuine 5/6, repeated digits, full-line refits and correction tracking") }

        // Drive the same local key handler as the manual result panel.
        func press(_ state: ResultState, _ text: String, _ modifiers: NSEvent.ModifierFlags = [],
                   code: UInt16 = 0) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                       timestamp: 0, windowNumber: 0, context: nil, characters: text,
                                       charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            return state.handleBandShortcut(event)
        }
        check(!settings.autoAdvanceBands)
        let editing = make(ambiguous)
        editing.selectDirection(.backward)
        let saved = editing.entries[2].sample
        check(press(editing, "2", .command) && editing.bandMenu?.current == .red)
        check(press(editing, "s") && press(editing, "a") && press(editing, "n"))
        check(editing.bandMenu?.number == 2 && editing.manuallyCorrectedBands == 0)
        check(press(editing, "3", .numericPad))
        check(editing.bandMenu == nil && editing.entries[2].color == .orange && editing.reading?.ohms == 13)
        check(editing.entries[2].sample == saved && editing.entries[2].manuallyEdited)
        check(press(editing, "2", .command) && press(editing, "", code: 126))
        check(press(editing, "", code: 36) && editing.entries[2].color == .red)
        check(press(editing, "2", .command) && press(editing, "", code: 125))
        check(press(editing, "", code: 53) && editing.bandMenu == nil && editing.entries[2].color == .red)
        check(!press(editing, "", code: 53))
        check(!press(editing, "s"))
        check(press(editing, "2", .command) && press(editing, "u", .shift))
        check(editing.entries[2].color == .unknown && editing.entries[2].sample == saved)

        var requested: [Int] = []
        let observer = six.menuRequests.sink { requested.append($0) }
        defer { observer.cancel() }
        for count in 4...6 {
            check(press(six, String(count)) && six.selectedCount == count)
            requested.removeAll()
            for number in 1...6 {
                check(press(six, String(number), .command) == (number <= count))
                if number <= count {
                    check(six.bandMenu?.role == BandRole.at(number - 1, total: count))
                    check(press(six, "", code: 53))
                }
            }
            check(requested == Array(1...count) && six.selectedCount == count)
        }
        check(!press(six, "1") && !press(six, "4", .option) && !press(six, "5", [.command, .shift]))
        check(!press(six, "a", .command) && !press(six, "7", .command))
        check(press(six, "a") && six.selectedCount == 0 && six.bandCount == 6)
        check(press(six, "6", .command) && press(six, "9") && six.bandMenu?.role == .temperature)
        check(press(six, "5") && six.reading?.ppmPerKelvin == 20)
        if failures == 0 { print("PASS count shortcuts, command menus, invalid keys, arrows, Esc, keypad and reverse-order edits") }

        check(BandRole.digit(1).allowedColors.map(\.menuKey).joined() == "U0123456789")
        check(BandRole.multiplier.allowedColors.map(\.menuKey).joined() == "U0123456789GS")
        check(BandRole.tolerance.allowedColors.map(\.menuKey).joined() == "U125678GSN")
        check(BandRole.temperature.allowedColors.map(\.menuKey).joined() == "U012345678")
        let sequence = make(ambiguous)
        settings.autoAdvanceBands = true
        defer { settings.autoAdvanceBands = false }
        check(press(sequence, "1", .command))
        for (offset, key) in ["4","7","2","G"].enumerated() {
            check(sequence.bandMenu?.number == offset + 1 && press(sequence, key))
        }
        check(sequence.bandMenu == nil && sequence.reading?.ohms == 4700)
        check(sequence.reading?.tolerancePercent == 5 && sequence.selectedCount == 0)
        check(sequence.manuallyCorrectedBands == 4 && !sequence.inspection.menuOpen)
        check(press(sequence, "4", .command) && press(sequence, "s") && sequence.reading?.tolerancePercent == 10)
        check(press(sequence, "4", .command) && press(sequence, "N") && sequence.reading?.tolerancePercent == 20)
        check(press(sequence, "3", .command) && press(sequence, "S") && sequence.bandMenu?.number == 4)
        check(press(sequence, "", code: 53) && sequence.bandMenu == nil)
        check(abs((sequence.reading?.ohms ?? 0) - 0.47) < 0.0001)
        if failures == 0 { print("PASS all popup key maps and auto-advance through 4.7 kΩ ±5%, silver and none") }

        // Render a known white frame under the actual manual capture overlay.
        let width = 900, height = 280
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        let overlay = SelectionOverlay(frame: rect)
        overlay.capturedFrame = context.makeImage()
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(rect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        overlay.draw(rect)
        NSGraphicsContext.restoreGraphicsState()
        let rendered = ImagePixels(image: context.makeImage()!)!
        check(rendered.color(x: 450, y: 170).hex == "#FFFFFF")
        check(rendered.color(x: 10, y: 44).hex == "#FFFFFF")
        let dark = (100..<800).filter { rendered.color(x: $0, y: 44).r < 100 }
        check(dark.count > 100, "Instruction background missing")
        if failures == 0 { print("PASS manual capture plaque and undimmed surroundings") }
    }
}
