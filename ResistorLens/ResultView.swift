import AppKit
import SwiftUI
import AVFoundation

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

struct BandEntry {
    var color: BandColor
    /// Nil if no evidence was available for that band.
    var confidencePercent: Int?
    var manuallyEdited: Bool = false
    var sample: RGB? = nil
    var fraction: ClosedRange<Double>? = nil
}

@MainActor
final class ResultState: ObservableObject {
    @Published var bandCount: Int
    @Published private(set) var entries: [BandEntry]
    @Published private(set) var note: String
    @Published private(set) var scanLine: ScanLine
    private var selectedCount: Int
    let inspection = InspectionSession()
    let capturedCrop: CapturedResistorCrop?
    private let speaker = AVSpeechSynthesizer()
    private let speechSettings: AppSettings

    init(detection: DetectionResult, crop: CapturedResistorCrop? = nil,
         preferredBandCount: Int = 0, speechSettings: AppSettings) {
        self.speechSettings = speechSettings
        self.capturedCrop = crop
        self.scanLine = crop?.originalLine ?? ScanLine(start: .zero, end: .zero)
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
        var rows = detection.bands.prefix(6).map {
            BandEntry(color: $0.color, confidencePercent: $0.confidencePercent,
                      sample: $0.sample, fraction: $0.fraction)
        }
        while rows.count < 6 { rows.append(BandEntry(color: .unknown, confidencePercent: nil)) }
        return rows
    }

    func selectCount(_ value: Int) {
        selectedCount = value
        bandCount = value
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
        guard line.isLongEnough, line != original?.line else { cancelPreview(); return }
        stopPreview()
        applyScan(line)
        speaker.stopSpeaking(at: .immediate)
        if speechSettings.automaticallySpeak { speakResult() }
    }

    private func applyScan(_ line: ScanLine) {
        guard let crop = capturedCrop else { return }
        let result = crop.detect(line)
        scanLine = line
        entries = Self.makeEntries(result)
        bandCount = Self.count(for: result, preferred: selectedCount)
        note = result.note
    }

    func bandRole(at pixel: CGPoint) -> BandRole? {
        guard let fraction = scanLine.fraction(at: pixel),
              let index = entries.prefix(bandCount).firstIndex(where: {
                  $0.fraction?.contains(fraction) == true
              }) else { return nil }
        return BandRole.at(index, total: bandCount)
    }

    var currentColors: [BandColor] {
        Array(entries.prefix(bandCount).map(\.color))
    }

    var reading: ResistorReading? { ResistorDecoder.decode(currentColors) }

    /// Review counts never convert heuristic confidence into a probability.
    /// Unrecognized bands and manually corrected bands are separate states.
    func bandsNeedingReview(threshold: Int) -> Int {
        entries.prefix(bandCount).filter { entry in
            !entry.manuallyEdited && (entry.confidencePercent ?? 0) < threshold
        }.count
    }

    func warningAssessment(averageThreshold: Int, criticalThreshold: Int) -> ConfidenceWarningAssessment {
        ConfidenceWarningAssessment.evaluate(entries.prefix(bandCount).map { entry in
            ConfidenceWarningInput(confidencePercent: entry.confidencePercent,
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

    func confidenceLabel(for index: Int) -> String {
        guard entries.indices.contains(index) else { return "Not detected" }
        let entry = entries[index]
        if entry.manuallyEdited { return "Manual override" }
        if let confidence = entry.confidencePercent { return "Confidence \(confidence)%" }
        return "Not detected"
    }

    func reverse() {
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label { Text("Resistor Radar") } icon: { Image(nsImage: SchematicIcon.menu) }
                        .font(.headline)
                    Spacer()
                    Text("©2026 Chris Athanas")
                        .font(.caption)
                    Text("v14 - Screen-image estimate")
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
                VStack(spacing: 3) {
                    if let reading = state.reading {
                        Text(reading.formattedResistance)
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                            .accessibilityLabel("Estimated resistance: \(reading.formattedResistance)")
                        Text(reading.formattedTolerance + " tolerance" +
                             (reading.ppmPerKelvin.map { " • \($0) ppm/K" } ?? ""))
                            .font(.subheadline)
                    } else {
                        Text("Review band colors")
                            .font(.system(size: 26, weight: .semibold))
                        Text("Choose valid colors below to calculate resistance")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 68)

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
                        ResistorIllustration(colors: state.currentColors,
                                             highContrastEdges: settings.highContrastEdges)
                            .frame(height: 150)
                            .frame(maxWidth: .infinity)
                            .background(Color(nsColor: .textBackgroundColor),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                ColorInspector(session: state.inspection,
                                               source: .decoded(state.currentColors, settings.highContrastEdges))
                                    .allowsHitTesting(false)
                            }
                        if warning.shouldWarn {
                            ConfidenceBanner(warning: warning)
                        }
                        Toggle("High-contrast band edges", isOn: $settings.highContrastEdges)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        Text("Hold Option over the preview to inspect highlights and band colors.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.55),
                                in: RoundedRectangle(cornerRadius: 12))
                }

                Picker("Number of bands", selection: Binding(get: { state.bandCount }, set: state.selectCount)) {
                    Text("4 bands").tag(4)
                    Text("5 bands").tag(5)
                    Text("6 bands").tag(6)
                }
                .pickerStyle(.segmented)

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

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Band editor").font(.headline)
                        Spacer()
                        Text("Hold Option over Sample or Standard to inspect a color.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(0..<state.bandCount, id: \.self) { index in
                        let role = BandRole.at(index, total: state.bandCount)
                        let color = state.entries[index].color

                        HStack(spacing: 12) {
                            BandSwatches(entry: state.entries[index], role: role, session: state.inspection)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Band \(index + 1) · \(role.title)")
                                    .font(.subheadline.weight(.medium))
                                Text(state.confidenceLabel(for: index))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if !state.entries[index].manuallyEdited,
                                   let confidence = state.entries[index].confidencePercent,
                                   confidence < settings.warningThreshold {
                                    Label("Review color", systemImage: "exclamationmark.triangle")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                            }

                            Spacer(minLength: 6)

                            Picker("Band \(index + 1) \(role.title)", selection: Binding(
                                get: { state.entries[index].color },
                                set: { state.setColor($0, at: index) }
                            )) {
                                ForEach(role.allowedColors) { option in
                                    Text(role.menuLabel(for: option)).tag(option)
                                }
                                if !role.allowedColors.contains(color) {
                                    Text("\(color.rawValue) — invalid for this position")
                                        .tag(color)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 200, alignment: .trailing)
                            .accessibilityLabel("Band \(index + 1), \(role.title), \(state.confidenceLabel(for: index))")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55),
                                    in: RoundedRectangle(cornerRadius: 9))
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

                HStack(spacing: 8) {
                    Button("Reverse order") { state.reverse() }
                    Spacer()
                    Button("Speak") { state.speakResult() }
                        .disabled(state.reading == nil)
                    Button("Copy") { state.copyResult() }
                        .disabled(state.reading == nil)
                    Button("Try again") { rescan() }
                        .buttonStyle(.borderedProminent)
                }

                Text("Verify the result with a multimeter before using the resistor in a circuit.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .frame(minWidth: 710, minHeight: 620)
        .onExitCommand { NSApp.keyWindow?.close() }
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

private struct BandSwatches: View {
    let entry: BandEntry
    let role: BandRole
    let session: InspectionSession

    var body: some View {
        HStack(spacing: 5) {
            chip("Sample", entry.sample?.displayColor, entry.sample?.hex ?? "No sample",
                 .sample(entry.sample, role))
            chip("Standard", entry.color == .unknown || entry.color == .none ? nil : entry.color.swatch,
                 entry.color.rawValue, .standard(entry.color, role))
        }
    }

    private func chip(_ title: String, _ color: Color?, _ detail: String,
                      _ source: InspectionSource) -> some View {
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 4)
                .fill(color ?? Color.clear)
                .frame(width: 49, height: 24)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white, lineWidth: 2))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.black.opacity(0.75)))
                .overlay { if color == nil { Text("—") } }
                .overlay {
                    ColorInspector(session: session, source: source)
                        .allowsHitTesting(false)
                }
            Text(title).font(.caption2.weight(.medium))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + " " + detail)
    }
}
