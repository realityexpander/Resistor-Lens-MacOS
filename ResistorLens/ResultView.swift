import AppKit
import SwiftUI
import AVFoundation
import Combine

// Fixed, saturated reference colors. Image matching uses the separate
// pigment references in ColorBandDetector.
extension RGB {
    var displayColor: Color {
        Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: 1)
    }
}

extension BandColor {
    var swatch: Color {
        switch self {
        case .unknown: return Color(red: 0.48, green: 0.48, blue: 0.50)
        case .black: return Color(white: 0.02)
        case .brown: return Color(red: 0.54, green: 0.23, blue: 0.035)
        case .red: return Color(red: 1, green: 0, blue: 0)
        case .orange: return Color(red: 1, green: 0.48, blue: 0)
        case .yellow: return Color(red: 1, green: 0.94, blue: 0)
        case .green: return Color(red: 0, green: 0.78, blue: 0.12)
        case .blue: return Color(red: 0, green: 0.24, blue: 1)
        case .violet: return Color(red: 0.65, green: 0, blue: 1)
        case .gray: return Color(white: 0.48)
        case .white: return Color(white: 1)
        case .gold: return Color(red: 0.86, green: 0.62, blue: 0.01)
        case .silver: return Color(red: 0.76, green: 0.79, blue: 0.84)
        case .none: return .clear // An absent tolerance band is not painted.
        }
    }
}

extension ColorReading {
    @MainActor
    static func standard(_ color: BandColor, role: BandRole) -> ColorReading? {
        guard color != .unknown, color != .none,
              let swatch = NSColor(color.swatch).usingColorSpace(.sRGB) else { return nil }
        let rgb = RGB(r: swatch.redComponent * 255, g: swatch.greenComponent * 255,
                      b: swatch.blueComponent * 255)
        return ColorReading(rgb, color: color, role: role)
    }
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

    var confidenceLabel: String {
        if manuallyEdited { return "Manual override" }
        guard let confidencePercent else { return "Not detected" }
        return adjustmentDistance == nil ? "Confidence \(confidencePercent)%" : "Original match \(confidencePercent)%"
    }

    func needsReview(_ threshold: Int) -> Bool {
        !manuallyEdited && (adjustmentDistance != nil || (confidencePercent ?? 0) < threshold)
    }

    func sampledReading(role: BandRole) -> ColorReading? {
        sample.map { ColorReading($0, color: detectedColor, role: role) }
    }
}

/// Evaluate each direction independently. A gold tolerance stripe in one
/// interpretation may be a digit in the other.
struct ManualReading {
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
}

enum ReadingDirection {
    case forward, backward

    var label: String { self == .forward ? "1 → 2" : "2 → 1" }

    // The mapping works in either direction. Samples always stay in endpoint order.
    func index(_ index: Int, count: Int) -> Int {
        self == .forward ? index : count - 1 - index
    }
}

extension BandColor {
    var menuKey: String {
        switch self {
        case .unknown: return "U"
        case .gold: return "G"
        case .silver: return "S"
        case .none: return "N"
        default: return digit.map(String.init) ?? ""
        }
    }
}

struct BandMenu {
    let number: Int
    let direction: ReadingDirection
    let role: BandRole
    let current: BandColor
    let choices: [BandColor]
    var highlight: Int

    init(number: Int, direction: ReadingDirection, colors: [BandColor]) {
        self.number = number
        self.direction = direction
        role = BandRole.at(number - 1, total: colors.count)
        current = colors[number - 1]
        choices = role.allowedColors
        highlight = choices.firstIndex(of: current) ?? 0
    }
}

enum BandShortcut: Equatable {
    case count(Int)
    case menu(Int) // One-based position in the displayed reading.

    static func match(_ key: String, modifiers: NSEvent.ModifierFlags, count: Int) -> Self? {
        let flags = modifiers.intersection([.command, .shift, .option, .control])
        if flags.isEmpty && key.lowercased() == "a" { return .count(0) }
        guard key.count == 1, let number = Int(key) else { return nil }
        if flags.isEmpty && (4...6).contains(number) { return .count(number) }
        if flags == .command && (1...count).contains(number) { return .menu(number) }
        return nil
    }
}

@MainActor
final class ResultState: ObservableObject {
    @Published var bandCount: Int
    @Published private(set) var entries: [BandEntry]
    @Published private(set) var note: String
    @Published private(set) var scanLine: ScanLine
    @Published private(set) var selectedCount: Int
    @Published private var chosenDirection: ReadingDirection?
    private let initialCount: Int
    let inspection = InspectionSession()
    let menuRequests = PassthroughSubject<Int, Never>()
    @Published private(set) var bandMenu: BandMenu?

    func openBandMenu(_ number: Int) {
        guard (1...bandCount).contains(number) else { return }
        inspection.menuOpen = true
        bandMenu = BandMenu(number: number, direction: activeDirection, colors: displayColors)
        menuRequests.send(number)
    }

    func dismissBandMenu() {
        guard bandMenu != nil else { return }
        bandMenu = nil
        inspection.menuOpen = false
    }

    func highlightChoice(_ index: Int) {
        guard let menu = bandMenu, menu.choices.indices.contains(index), menu.highlight != index else { return }
        bandMenu?.highlight = index
    }

    func chooseBandColor(_ color: BandColor) {
        guard let menu = bandMenu, menu.choices.contains(color) else { return }
        setColor(color, at: menu.direction.index(menu.number - 1, count: bandCount))
        if speechSettings.autoAdvanceBands && menu.number < bandCount {
            openBandMenu(menu.number + 1)
        } else {
            dismissBandMenu()
        }
    }

    func handleBandShortcut(_ event: NSEvent) -> Bool {
        let key = event.charactersIgnoringModifiers ?? ""
        if let menu = bandMenu {
            // Consume unmapped character keys so they cannot reach the result
            // window's A/4/5/6, Speak, Flip or Try Again commands.
            let flags = event.modifierFlags.intersection([.command, .option, .control])
            if !flags.isEmpty {
                if case .menu(let number) = BandShortcut.match(key, modifiers: event.modifierFlags, count: bandCount) {
                    if !event.isARepeat { openBandMenu(number) }
                    return true
                }
                return false
            }
            switch event.keyCode {
            case 126: highlightChoice(max(0, menu.highlight - 1))
            case 125: highlightChoice(min(menu.choices.count - 1, menu.highlight + 1))
            case 53: dismissBandMenu()
            case 36, 76:
                if !event.isARepeat { chooseBandColor(menu.choices[menu.highlight]) }
            default:
                if !event.isARepeat, let choice = menu.choices.first(where: { $0.menuKey == key.uppercased() }) {
                    chooseBandColor(choice)
                }
            }
            return true
        }
        // Holding S after choosing Silver must not trigger Speak on repeat.
        if event.isARepeat && key.lowercased() == "s" { return true }
        guard let action = BandShortcut.match(key, modifiers: event.modifierFlags, count: bandCount)
        else { return false }
        if !event.isARepeat {
            switch action {
            case .count(let choice): selectCount(choice)
            case .menu(let number): openBandMenu(number)
            }
        }
        return true
    }

    let capturedCrop: CapturedResistorCrop?
    private let speaker = AVSpeechSynthesizer()
    private let speechSettings: AppSettings

    init(detection: DetectionResult, crop: CapturedResistorCrop? = nil,
         preferredBandCount: Int = 0, speechSettings: AppSettings) {
        self.speechSettings = speechSettings
        self.capturedCrop = crop
        self.scanLine = crop?.originalLine ?? ScanLine(start: .zero, end: .zero)
        self.initialCount = Self.count(for: detection, preferred: 0)
        self.selectedCount = preferredBandCount
        self.bandCount = Self.count(for: detection, preferred: preferredBandCount)
        self.entries = Self.makeEntries(detection)
        self.note = detection.note
    }

    private static func count(for detection: DetectionResult, preferred: Int) -> Int {
        if (4...6).contains(preferred) { return preferred }
        return (4...6).contains(detection.bands.count) ? detection.bands.count : 4
    }

    private static func makeEntries(_ detection: DetectionResult) -> [BandEntry] {
        var rows = detection.bands.prefix(6).map { BandEntry($0) }
        while rows.count < 6 { rows.append(BandEntry(nil)) }
        return rows
    }

    func selectCount(_ value: Int) {
        guard [0, 4, 5, 6].contains(value), selectedCount != value else { return }
        dismissBandMenu()
        cancelPreview()
        speaker.stopSpeaking(at: .immediate)
        selectedCount = value
        guard capturedCrop != nil else {
            bandCount = value == 0 ? initialCount : value
            return
        }
        // Always re-fit across the original span. Transfer corrections only to
        // the same measured stripe, never to a different stripe at its old index.
        let corrections = entries.prefix(bandCount).filter(\.manuallyEdited)
        applyScan(scanLine)
        for correction in corrections {
            guard let range = correction.fraction else { continue }
            let midpoint = (range.lowerBound + range.upperBound) / 2
            if let index = entries.prefix(bandCount).firstIndex(where: {
                $0.fraction?.contains(midpoint) == true
            }) {
                setColor(correction.color, at: index)
            }
        }
    }

    // Coalesce rapid pointer events. A drag uses the original endpoints and
    // commits only once, so dragging never accumulates deltas or repeats speech.
    private var original: (line: ScanLine, bands: [BandEntry], count: Int, note: String)?
    private var pending: ScanLine?
    private var previewTask: Task<Void, Never>?

    func preview(_ line: ScanLine) {
        guard line.isLongEnough else { cancelPreview(); return }
        if original == nil {
            original = (scanLine, entries, bandCount, note)
            speaker.stopSpeaking(at: .immediate)
        }
        pending = line
        guard previewTask == nil else { return }
        previewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000)
            guard !Task.isCancelled, let self, let latest = self.pending else { return }
            self.previewTask = nil
            self.pending = nil
            self.applyScan(latest)
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        pending = nil
        original = nil
    }

    func cancelPreview() {
        guard let original else { return }
        stopPreview()
        scanLine = original.line
        entries = original.bands
        bandCount = original.count
        note = original.note
    }

    func remeasure(_ line: ScanLine) {
        dismissBandMenu()
        guard line.isLongEnough, line != original?.line else { cancelPreview(); return }
        stopPreview()
        applyScan(line)
        speaker.stopSpeaking(at: .immediate)
        if speechSettings.automaticallySpeak { speakResult() }
    }

    private func applyScan(_ line: ScanLine) {
        guard let crop = capturedCrop else { return }
        let result = crop.detect(line, preferredCount: selectedCount)
        scanLine = line
        entries = Self.makeEntries(result)
        bandCount = Self.count(for: result, preferred: selectedCount)
        note = result.note
    }

    func bandRole(at pixel: CGPoint, in direction: ReadingDirection = .forward) -> BandRole? {
        let fraction = scanLine.fraction(at: pixel)
        guard let index = entries.prefix(bandCount).firstIndex(where: { entry in
            if let region = entry.region { return region.contains(pixel) }
            guard let fraction else { return false }
            return entry.fraction?.contains(fraction) == true
        }) else { return nil }
        return BandRole.at(direction.index(index, count: bandCount), total: bandCount)
    }

    var currentColors: [BandColor] {
        Array(entries.prefix(bandCount).map(\.color))
    }

    func interpretation(_ direction: ReadingDirection) -> ManualReading {
        ManualReading(entries.prefix(bandCount), direction: direction)
    }

    func colors(in direction: ReadingDirection) -> [BandColor] {
        interpretation(direction).bands.map(\.color)
    }

    func reading(in direction: ReadingDirection) -> ResistorReading? {
        interpretation(direction).reading
    }

    func selectDirection(_ direction: ReadingDirection) {
        guard reading(in: direction) != nil else { return }
        speaker.stopSpeaking(at: .immediate)
        chosenDirection = direction
    }

    var activeDirection: ReadingDirection {
        // A partial entry can temporarily make only the opposite code legal.
        // Keep the physical order fixed until the menu sequence finishes.
        if let menu = bandMenu { return menu.direction }
        let forward = interpretation(.forward)
        let backward = interpretation(.backward)
        if (forward.reading == nil) != (backward.reading == nil) {
            return forward.reading != nil ? .forward : .backward
        }
        if let chosenDirection { return chosenDirection }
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
                guard let left = entries[min(a, b)].fraction,
                      let right = entries[max(a, b)].fraction else { return 0 }
                return right.lowerBound - left.upperBound
            }
            if gap(.backward) > gap(.forward) + 0.04 { return .backward }
        }
        return .forward
    }

    var displayColors: [BandColor] { colors(in: activeDirection) }
    var reading: ResistorReading? { reading(in: activeDirection) }

    var detectedCount: Int { entries.prefix(bandCount).filter { $0.fraction != nil }.count }

    func issue(in direction: ReadingDirection) -> String {
        let colors = colors(in: direction)
        if colors.contains(.unknown) {
            if selectedCount > detectedCount && detectedCount >= 4 {
                return "Found \(detectedCount) of \(selectedCount) bands. Try Auto."
            }
            return "Choose the uncertain colors below"
        }
        for (index, color) in colors.enumerated() {
            let role = BandRole.at(index, total: bandCount)
            if index == 0 && (color.digit ?? 0) == 0 {
                return "\(color.rawValue) cannot be the first digit"
            }
            if !role.allowedColors.contains(color) {
                return "\(color.rawValue) is invalid for \(role.title.lowercased())"
            }
        }
        return "Check the order and band count"
    }

    /// Review counts never convert heuristic confidence into a probability.
    /// Unrecognized bands and manually corrected bands are separate states.
    func bandsNeedingReview(threshold: Int) -> Int {
        interpretation(activeDirection).bands.filter { $0.needsReview(threshold) }.count
    }

    func warningAssessment(averageThreshold: Int, criticalThreshold: Int) -> ConfidenceWarningAssessment {
        let direction = activeDirection
        return ConfidenceWarningAssessment.evaluate((0..<bandCount).map { position in
            let entry = entries[direction.index(position, count: bandCount)]
            return ConfidenceWarningInput(confidencePercent: entry.confidencePercent,
                                   manuallyEdited: entry.manuallyEdited)
        }, averageThreshold: averageThreshold, criticalThreshold: criticalThreshold)
    }

    var manuallyCorrectedBands: Int {
        entries.prefix(bandCount).filter(\.manuallyEdited).count
    }

    func setColor(_ newColor: BandColor, at index: Int) {
        guard (0..<bandCount).contains(index) else { return }
        entries[index].color = newColor
        // A manual selection is not assigned artificial 100% confidence.
        entries[index].manuallyEdited = true
    }

    func reverse() {
        dismissBandMenu()
        cancelPreview()
        speaker.stopSpeaking(at: .immediate)
        scanLine = scanLine.reversed
        let reversed = Array(entries.prefix(bandCount).reversed())
        for index in reversed.indices {
            var entry = reversed[index]
            if let range = entry.fraction {
                entry.fraction = (1 - range.upperBound)...(1 - range.lowerBound)
            }
            entries[index] = entry
        }
    }

    func copyResult() {
        guard let reading else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reading.fullDescription, forType: .string)
    }

    func speakResult() {
        guard let reading else { return }
        speaker.stopSpeaking(at: .immediate)
        let spoken = reading.fullDescription
            .replacingOccurrences(of: "Ω", with: " ohms ")
            .replacingOccurrences(of: "±", with: " plus or minus ")
        let utterance = AVSpeechUtterance(string: spoken)
        utterance.rate = Float(speechSettings.speechRate)
        if !speechSettings.speechVoiceIdentifier.isEmpty {
            utterance.voice = AVSpeechSynthesisVoice(identifier: speechSettings.speechVoiceIdentifier)
        }
        speaker.speak(utterance)
    }
}

struct ResultView: View {
    @ObservedObject var state: ResultState
    @ObservedObject var settings: AppSettings
    let rescan: () -> Void
    let showSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                results.onReceive(state.menuRequests) { number in
                    proxy.scrollTo(number)
                }
            }
            Divider()
            actions
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
        }
        .frame(minWidth: 710, minHeight: 620)
        .overlayPreferenceValue(BandMenuAnchors.self) { anchors in
            if let menu = state.bandMenu {
                GeometryReader { geometry in
                    let anchor = anchors[menu.number].map { geometry[$0] }
                    BandMenuOverlay(state: state, menu: menu, anchor: anchor, size: geometry.size)
                }
            }
        }
        .onExitCommand {
            if state.bandMenu != nil { state.dismissBandMenu() }
            else { NSApp.keyWindow?.close() }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            // The magnifier handles F when present, including its drag guard.
            let flip = Button("Flip Order - F") { state.reverse() }
            if state.capturedCrop == nil {
                flip.keyboardShortcut("f", modifiers: [])
            } else {
                flip
            }
            Spacer()
            Text("Press S to hear the selected value.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Speak - S") { state.speakResult() }
                .keyboardShortcut("s", modifiers: [])
                .disabled(state.reading == nil)
            Button("Copy ⌘C") { state.copyResult() }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(state.reading == nil)
            Button("Try Again - T") { rescan() }
                .keyboardShortcut("t", modifiers: [])
                .buttonStyle(.borderedProminent)
        }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label { Text("Resistor Radar") } icon: { Image(nsImage: SchematicIcon.menu) }
                        .font(.headline)
                    Spacer()
                    Text("©2026 Chris Athanas")
                        .font(.caption)
                    Text("v22 – Screen-image estimate")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(action: showSettings) {
                        Image(systemName: "gearshape")
                    }
                    .help("Settings… (⌘,)")
                    .accessibilityLabel("Open Settings")
                }

                let warning = state.warningAssessment(
                    averageThreshold: settings.averageWarningThreshold,
                    criticalThreshold: settings.criticalBandThreshold
                )
                Divider()
                HStack(spacing: 10) {
                    DirectionReading(state: state, direction: .forward)
                    Divider()
                    DirectionReading(state: state, direction: .backward)
                }
                .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Captured resistor · magnifier")
                            .font(.headline)
                        if let crop = state.capturedCrop {
                            SourceCropView(crop: crop, state: state, settings: settings)
                        } else {
                            Text("Could not create a crop from this selection. Try drawing the line again.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 150)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.55),
                                in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Decoded resistor · live preview")
                            .font(.headline)
                        ResistorIllustration(colors: state.displayColors,
                                             highContrastEdges: settings.highContrastEdges)
                            .frame(height: 150)
                            .frame(maxWidth: .infinity)
                            .background(Color(nsColor: .textBackgroundColor),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                ColorInspector(session: state.inspection,
                                               source: .decoded(state.displayColors))
                                    .allowsHitTesting(false)
                            }
                        if warning.shouldWarn {
                            ConfidenceBanner(warning: warning)
                        }
                        Toggle("High-contrast band edges", isOn: $settings.highContrastEdges)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        Text("Hold Option over a band to inspect its decoded color.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.55),
                                in: RoundedRectangle(cornerRadius: 12))
                }

                Picker("Number of bands", selection: Binding(get: { state.selectedCount }, set: state.selectCount)) {
                    Text(state.selectedCount == 0 ? "Auto (A) · \(state.detectedCount) found" : "Auto (A)").tag(0)
                    Text("4 bands").tag(4)
                    Text("5 bands").tag(5)
                    Text("6 bands").tag(6)
                }
                .pickerStyle(.segmented)
                .help("Press A for Auto, or 4, 5 or 6 to set the band count.")

                HStack(spacing: 8) {
                    let reviewCount = state.bandsNeedingReview(threshold: settings.warningThreshold)
                    Image(systemName: reviewCount > 0 ? "exclamationmark.triangle" : "info.circle")
                        .foregroundStyle(reviewCount > 0 ? Color.orange : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Average detected confidence: " + (warning.averagePercent.map {
                            String(format: "%.1f%% across %d band%@", $0, warning.evaluatedCount,
                                   warning.evaluatedCount == 1 ? "" : "s")
                        } ?? "N/A") + " (manual corrections excluded)")
                        Text("Review flags: \(reviewCount) • Manually corrected: \(state.manuallyCorrectedBands) • Per-band review hint: \(settings.warningThreshold)%")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Band editor").font(.headline)
                        Text(state.activeDirection.label).font(.subheadline.bold())
                        Spacer()
                        Text("Hold Option over Sampled or Standard to inspect a color.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    let direction = state.activeDirection
                    let displayed = state.interpretation(direction).bands
                    ForEach(displayed.indices, id: \.self) { position in
                        let index = direction.index(position, count: displayed.count)
                        let role = BandRole.at(position, total: displayed.count)
                        let entry = displayed[position]
                        let color = entry.color

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 12) {
                                BandSwatches(entry: entry, role: role, session: state.inspection)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Band \(position + 1) · \(role.title)")
                                        .font(.subheadline.weight(.medium))
                                    Text(entry.confidenceLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if entry.needsReview(settings.warningThreshold) {
                                        Label(entry.adjustmentDistance == nil ? "Review color" : "Auto-adjusted · review",
                                              systemImage: "exclamationmark.triangle")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }

                                Spacer(minLength: 6)

                                HStack(spacing: 6) {
                                    Button {
                                        state.openBandMenu(position + 1)
                                    } label: {
                                        HStack {
                                            Text(role.menuLabel(for: color)).lineLimit(1)
                                            Spacer(minLength: 2)
                                            Image(systemName: "chevron.up.chevron.down")
                                                .font(.caption.bold())
                                        }
                                        .frame(width: 180)
                                    }
                                    .accessibilityLabel("Band \(position + 1), \(role.title), \(entry.confidenceLabel)")
                                    .accessibilityValue(role.menuLabel(for: color))
                                    .accessibilityHint("Command \(position + 1) opens the color menu")
                                    .anchorPreference(key: BandMenuAnchors.self, value: .bounds) {
                                        [position + 1: $0]
                                    }
                                    Text("⌘\(position + 1)")
                                        .font(.callout.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                            }
                            if let match = state.entries[index].comparison,
                               role.allowedColors.contains(match.primary),
                               role.allowedColors.contains(match.alternate) {
                                BandChoices(match: match, selected: color, role: role) {
                                    state.setColor($0, at: index)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55),
                                    in: RoundedRectangle(cornerRadius: 9))
                        .id(position + 1)
                    }
                }

                Text(state.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Confidence percentages are uncalibrated color-match estimates, not accuracy probabilities. A manual override does not imply 100% confidence.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Verify the result with a multimeter before using the resistor in a circuit.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
        }
    }
}

private struct DirectionReading: View {
    @ObservedObject var state: ResultState
    let direction: ReadingDirection

    private func badge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 12, weight: .black))
            .foregroundStyle(.black)
            .frame(width: 20, height: 20)
            .background(number == 1 ? Color.yellow : Color.cyan, in: Circle())
            .overlay(Circle().stroke(.black, lineWidth: 1.5))
            .overlay(Circle().stroke(.white, lineWidth: 1).padding(-1.5))
    }

    var body: some View {
        let fit = state.interpretation(direction)
        let reading = fit.reading
        let selected = reading != nil && direction == state.activeDirection
        let incomplete = state.currentColors.contains(.unknown)
        let value = reading?.formattedResistance ?? (incomplete ? "Review band colors" : "Invalid order")
        let detail = reading.map { result in
            result.formattedTolerance + " tolerance" +
                (result.ppmPerKelvin.map { " • \($0) ppm/K" } ?? "") +
                (fit.adjustments.isEmpty ? "" : " • Auto-adjusted")
        } ?? state.issue(in: direction)
        Button {
            state.selectDirection(direction)
        } label: {
            VStack(spacing: 4) {
                Text(value)
                    .font(.system(size: reading == nil ? 26 : 38, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.58)
                    .frame(height: 44)
                Text(detail)
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                HStack(spacing: 9) {
                    badge(direction == .forward ? 1 : 2)
                    Image(systemName: "arrow.right").font(.headline)
                    badge(direction == .forward ? 2 : 1)
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
            .padding(10)
            .contentShape(Rectangle())
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor, lineWidth: 1.5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(Color.accentColor).padding(8)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(reading == nil)
        .help(reading == nil ? detail : "Use this direction for the preview, band editor, Copy and Speak")
        .accessibilityLabel("\(direction.label), \(value), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ConfidenceBanner: View {
    let warning: ConfidenceWarningAssessment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("WARNING: LOW CONFIDENCE", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .black))
                .minimumScaleFactor(0.85)
            Text(warning.details).font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.black)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 1, green: 0.87, blue: 0.26), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black, lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }
}

private struct BandChoices: View {
    let match: BandComparison
    let selected: BandColor
    let role: BandRole
    let choose: (BandColor) -> Void

    private func option(_ color: BandColor, _ percent: Int) -> some View {
        Button {
            choose(color)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selected == color ? "checkmark.circle.fill" : "circle")
                Text("\(color.rawValue) \(percent)%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
        }
        .controlSize(.small)
        .help("Use \(role.menuLabel(for: color)). Relative match scores only compare these two colors.")
        .accessibilityLabel("\(role.menuLabel(for: color)), \(percent) percent relative match")
        .accessibilityAddTraits(selected == color ? .isSelected : [])
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("Relative match").font(.caption.weight(.medium))
            option(match.primary, match.primaryPercent)
            option(match.alternate, 100 - match.primaryPercent)
            Text(match.reason).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BandMenuAnchors: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A window-local popup allows single-key choices without assigning global
/// key equivalents or relying on native menu type-ahead.
private struct BandMenuOverlay: View {
    @ObservedObject var state: ResultState
    let menu: BandMenu
    let anchor: CGRect?
    let size: CGSize

    private let width: CGFloat = 266
    private let row: CGFloat = 25
    private let header: CGFloat = 28

    var body: some View {
        let height = row * CGFloat(menu.choices.count) + header + 10
        let focus = CGFloat(menu.choices.firstIndex(of: menu.current) ?? 0) + 0.5
        let x = (anchor?.maxX ?? size.width - 52) - width
        let y = (anchor?.midY ?? size.height / 2) - 5 - header - focus * row
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture { state.dismissBandMenu() }
            VStack(spacing: 0) {
                HStack {
                    Text("Band \(menu.number) · \(menu.role.title)").bold()
                    Spacer()
                    Text("Esc").foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .frame(height: header)
                ForEach(menu.choices.indices, id: \.self) { index in
                    let color = menu.choices[index]
                    let active = menu.highlight == index
                    Button {
                        state.chooseBandColor(color)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark").font(.caption.bold())
                                .opacity(color == menu.current ? 1 : 0)
                                .frame(width: 12)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(color == .unknown || color == .none ? AnyShapeStyle(Color.clear) : color.standardFill)
                                .frame(width: 18, height: 16)
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(.primary.opacity(0.45)))
                            Text(menu.role.menuLabel(for: color)).lineLimit(1)
                            Spacer(minLength: 3)
                            Text(color.menuKey).font(.system(.body, design: .monospaced).bold())
                        }
                        .padding(.horizontal, 9)
                        .frame(height: row)
                        .foregroundStyle(active ? Color.white : Color.primary)
                        .background(active ? Color(red: 0.04, green: 0.28, blue: 0.70) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(menu.role.menuLabel(for: color)), key \(color.menuKey)")
                    .accessibilityAddTraits(color == menu.current ? .isSelected : [])
                    .onHover { inside in if inside { state.highlightChoice(index) } }
                }
            }
            .padding(5)
            .frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.25)))
            .shadow(color: .black.opacity(0.28), radius: 9, y: 3)
            .offset(x: max(8, min(x, size.width - width - 8)), y: max(8, min(y, size.height - height - 8)))
        }
    }
}

private struct BandSwatches: View {
    let entry: BandEntry
    let role: BandRole
    let session: InspectionSession

    var body: some View {
        let sampled = entry.sampledReading(role: role)
        let standard = ColorReading.standard(entry.color, role: role)
        HStack(spacing: 8) {
            chip("Sampled", name: sampled?.color.rawValue ?? "—",
                 fill: AnyShapeStyle(entry.sample?.displayColor ?? .clear), reading: sampled)
            chip("Standard", name: entry.color.rawValue,
                 fill: entry.color.standardFill, reading: standard)
        }
    }

    private func chip(_ title: String, name: String, fill: AnyShapeStyle,
                      reading: ColorReading?) -> some View {
        VStack(spacing: 2) {
            Text(name)
                .font(.subheadline.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            RoundedRectangle(cornerRadius: 4)
                .fill(reading == nil ? AnyShapeStyle(Color.clear) : fill)
                .frame(height: 24)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white, lineWidth: 2))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.black.opacity(0.75)))
                .overlay { if reading == nil { Text("—") } }
                .overlay {
                    ColorInspector(session: session, source: .swatch(reading))
                        .allowsHitTesting(false)
                }
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .frame(width: 68)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + " " + name)
        .accessibilityValue(reading?.components ?? "No color value")
    }
}
