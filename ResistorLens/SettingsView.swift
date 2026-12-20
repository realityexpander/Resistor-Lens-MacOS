import AppKit
import SwiftUI
import AVFoundation
import ServiceManagement

/// Owns a short-lived, application-local key event monitor. The monitor
/// captures its owner weakly so closing Settings can never leave a retained
/// window or global keystroke listener behind.
private final class ShortcutRecorder: ObservableObject {
    @Published private(set) var target: ShortcutAction?
    var recording: Bool { target != nil }
    @Published var message = ""
    private var monitor: Any?
    private var onStopped: (() -> Void)?

    func begin(_ action: ShortcutAction, register: @escaping (ShortcutSpec) -> String?,
               onStopped: @escaping () -> Void) {
        guard !recording else { return }
        target = action
        message = ""
        self.onStopped = onStopped
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording else { return event }
            if event.keyCode == 53 { // Esc cancels shortcut recording only
                self.stop()
                return nil
            }
            if event.isARepeat { return nil }
            var flags: UInt8 = 0
            if event.modifierFlags.contains(.shift) { flags |= ShortcutSpec.shift }
            if event.modifierFlags.contains(.option) { flags |= ShortcutSpec.option }
            if event.modifierFlags.contains(.control) { flags |= ShortcutSpec.control }
            if event.modifierFlags.contains(.command) { flags |= ShortcutSpec.command }
            let proposed = ShortcutSpec(keyCode: UInt32(event.keyCode), modifierBits: flags)
            if !proposed.isValid {
                self.message = "Use at least two modifiers with an A–Z or 0–9 key."
                NSSound.beep()
            } else if let issue = register(proposed) {
                self.message = issue
                NSSound.beep()
            } else {
                self.message = ""
                self.stop()
            }
            return nil // don't dispatch this recorded shortcut to a UI control
        }
    }

    func reset(_ action: ShortcutAction, register: (ShortcutSpec) -> String?) {
        if let issue = register(action.defaultShortcut) { message = issue; NSSound.beep() }
        else { message = "" }
    }

    func stop() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        target = nil
        let callback = onStopped
        onStopped = nil
        callback?()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        onStopped?() // defensive restore if the window disappears mid-recording
    }
}

/// Accessible Settings dialog. Shortcut recording only occurs after clicking
/// Record, and never uses a systemwide keyboard monitor.
struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let registerShortcut: (ShortcutAction, ShortcutSpec) -> String?
    let recordingChanged: (Bool) -> Void
    @StateObject private var recorder = ShortcutRecorder()
    @State private var voicePreview = AVSpeechSynthesizer()
    private var voiceOptions: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { a, b in
            let aEnglish = a.language.hasPrefix("en")
            let bEnglish = b.language.hasPrefix("en")
            if aEnglish != bEnglish { return aEnglish }
            if a.language != b.language { return a.language < b.language }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private func testVoice() {
        voicePreview.stopSpeaking(at: .immediate)
        let phrase = AVSpeechUtterance(string: "Four point seven kilo ohms, plus or minus five percent.")
        phrase.rate = Float(settings.speechRate)
        if !settings.speechVoiceIdentifier.isEmpty {
            phrase.voice = AVSpeechSynthesisVoice(identifier: settings.speechVoiceIdentifier)
        }
        voicePreview.speak(phrase)
    }

    private func radarControl(_ label: String, _ value: Binding<Int>, _ bounds: ClosedRange<Int>, _ units: String) -> some View {
        HStack {
            Text(label).frame(width: 135, alignment: .leading)
            Slider(value: Binding<Double>(get: { Double(value.wrappedValue) },
                                          set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(bounds.lowerBound)...Double(bounds.upperBound), step: 1)
            Text("\(value.wrappedValue) \(units)").monospacedDigit().frame(width: 85, alignment: .trailing)
            Stepper(label, value: value, in: bounds).labelsHidden()
        }
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let listening = recorder.target == action
        let register: (ShortcutSpec) -> String? = { registerShortcut(action, $0) }
        return HStack(spacing: 12) {
            Text(action.title)
                .frame(width: 120, alignment: .leading)
            Text(settings.shortcut(for: action).displayName)
                .font(.system(.headline, design: .monospaced))
                .frame(minWidth: 70)
                .accessibilityLabel("\(action.title) shortcut \(settings.shortcut(for: action).displayName)")
            Spacer()
            Button(listening ? "Cancel recording" : "Record Shortcut…") {
                if listening { recorder.stop() }
                else {
                    recordingChanged(true)
                    recorder.begin(action, register: register) { recordingChanged(false) }
                }
            }
            .disabled(recorder.recording && !listening)
            .accessibilityLabel(listening ? "Cancel recording" : "Record \(action.title) shortcut")
            Button("Reset") { recorder.reset(action, register: register) }
                .disabled(recorder.recording)
                .help("Restore \(action.defaultShortcut.displayName)")
                .accessibilityLabel("Reset \(action.title) shortcut")
        }
    }

    @MainActor func makePanel() -> EscapeClosingPanel {
        let panel = EscapeClosingPanel(contentRect: CGRect(x: 0, y: 0, width: 620, height: 730),
                                       styleMask: [.titled, .closable, .resizable],
                                       backing: .buffered, defer: false)
        panel.title = "Resistor Radar Settings"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: self)
        // AppKit controls the viewport height independently of the scroll content.
        host.sizingOptions = []
        panel.contentView = host
        panel.contentMinSize = NSSize(width: 620, height: 420)
        panel.contentMaxSize = NSSize(width: 620, height: 10_000)
        return panel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
            Text("Resistor Radar Settings")
                .font(.title2.bold())

            GroupBox("Activation") {
                VStack(alignment: .leading, spacing: 10) {
                    shortcutRow(.read)
                    shortcutRow(.hover)
                    Text(recorder.recording ? "Press two or more modifiers plus a letter or number. Esc cancels recording." :
                        "Read resistor starts a manual scan. Hover Detect turns the radar on or off. After a match, press Space to continue scanning or Esc to stop.")
                        .font(.caption)
                        .foregroundStyle(recorder.recording ? Color.accentColor : Color.secondary)
                    if !recorder.recording {
                        if !settings.shortcutAvailable {
                            Label("Read resistor shortcut unavailable. Record another combination.",
                                  systemImage: "exclamationmark.triangle").font(.caption)
                        }
                        if !settings.hoverShortcutAvailable {
                            Label("Hover Detect shortcut unavailable. Record another combination.",
                                  systemImage: "exclamationmark.triangle").font(.caption)
                        }
                    }
                    if !recorder.message.isEmpty {
                        Text(recorder.message)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(6)
            }

            GroupBox("Reading defaults and visibility") {
                VStack(alignment: .leading, spacing: 11) {
                    Picker("Initial number of bands", selection: $settings.preferredBandCount) {
                        Text("Automatic").tag(0)
                        Text("4 bands").tag(4)
                        Text("5 bands").tag(5)
                        Text("6 bands").tag(6)
                    }
                    Toggle("Auto-advance to the next band after choosing a color", isOn: $settings.autoAdvanceBands)
                    Toggle("High-contrast black/white band edges", isOn: $settings.highContrastEdges)
                    Toggle("Show line between endpoints by default", isOn: $settings.showScanLine)
                    Toggle("Sharp pixels by default", isOn: $settings.sharpPixels)
                    HStack(spacing: 10) {
                        Text("Initial zoom")
                            .frame(width: 90, alignment: .leading)
                        Slider(value: $settings.defaultZoom, in: 1...4, step: 0.25)
                        Text(String(format: "%.2f×", settings.defaultZoom))
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                .padding(6)
            }

            GroupBox("Startup and windows") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Launch Resistor Radar at Login", isOn: Binding(
                        get: { settings.launchAtLoginEnabled },
                        set: { settings.setLaunchAtLogin($0) }
                    ))
                    if let message = settings.loginItemMessage {
                        Label(message, systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if SMAppService.mainApp.status == .requiresApproval {
                            Button("Open Login Items Settings…") {
                                SMAppService.openSystemSettingsLoginItems()
                            }
                        }
                    }
                    Text("For reliable login-item registration, run an installed, signed app from Applications, rather than an Xcode temporary build.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Remember result window position and size",
                           isOn: $settings.rememberResultWindow)
                    Text("The result window position is saved when it closes; if disabled, new results appear near your last selection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            GroupBox("Feedback and speech") {
                VStack(alignment: .leading, spacing: 11) {
                    Toggle("Speak resistance automatically after a successful detection",
                           isOn: $settings.automaticallySpeak)
                    Picker("Speech voice", selection: $settings.speechVoiceIdentifier) {
                        Text("System default").tag("")
                        ForEach(voiceOptions, id: \.identifier) { voice in
                            Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                        }
                    }
                    HStack(spacing: 10) {
                        Text("Speech rate").frame(width: 100, alignment: .leading)
                        Text("Slow").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $settings.speechRate, in: 0.35...0.65, step: 0.025)
                        Text("Fast").font(.caption).foregroundStyle(.secondary)
                        Text(String(format: "%.2f", settings.speechRate))
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 44, alignment: .trailing)
                    }
                    HStack {
                        Spacer()
                        Button("Test Voice") { testVoice() }
                    }
                    HStack(spacing: 10) {
                        Text("Per-band review hint")
                            .frame(width: 135, alignment: .leading)
                        Slider(value: Binding(
                            get: { Double(settings.warningThreshold) },
                            set: { settings.warningThreshold = Int($0.rounded()) }
                        ), in: 50...95, step: 5)
                        Text("\(settings.warningThreshold)%")
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 45, alignment: .trailing)
                    }
                    Divider()
                    Text("Prominent yellow warning banner")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 10) {
                        Text("Average below")
                            .frame(width: 135, alignment: .leading)
                        Slider(value: Binding(
                            get: { Double(settings.averageWarningThreshold) },
                            set: { settings.averageWarningThreshold = Int($0.rounded()) }
                        ), in: 40...85, step: 5)
                        Text("\(settings.averageWarningThreshold)%")
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 45, alignment: .trailing)
                    }
                    HStack(spacing: 10) {
                        Text("Any band below")
                            .frame(width: 135, alignment: .leading)
                        Slider(value: Binding(
                            get: { Double(settings.criticalBandThreshold) },
                            set: { settings.criticalBandThreshold = Int($0.rounded()) }
                        ), in: 10...50, step: 5)
                        Text("\(settings.criticalBandThreshold)%")
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 45, alignment: .trailing)
                    }
                    Text("The banner also appears if any active band was not detected. Manually corrected bands have no detector confidence and are excluded from the average. The separate per-band review hint above remains available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Confidence scores are image-matching heuristics, not measured probabilities.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            GroupBox("Hover Detect • Radar") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Enable Hover Detect", isOn: $settings.hoverEnabled)
                    Toggle("Only while holding Shift and Option (⇧⌥)", isOn: $settings.hoverRequiresKeys)
                    Picker("Hover detection sensitivity", selection: $settings.hoverSensitivity) {
                        Text("Low · fewer false detections").tag(0)
                        Text("Balanced").tag(1)
                        Text("High · find faint bands").tag(2)
                    }
                    radarControl("Maximum radius", $settings.radarRadius, 25...300, "px")
                    radarControl("Show above", $settings.radarThreshold, 0...95, "%")
                    radarControl("Radius growth", $settings.radarSpeed, 5...120, "px/s")
                    radarControl("Visible sweep", $settings.radarRPM, 15...180, "rpm")
                    radarControl("Start point jitter", $settings.radarJitter, 0...15, "px")
                    Text("Point at either end of the resistor. Radar checks up to 20% farther for a reading that agrees across nearby scan lines, within the maximum radius. Press Space to continue or move the mouse to scan from a new point. Jitter checks nearby starting points without moving the cursor. Set it to 0 for exact placement. The visible sweep speed only affects animation. Press Esc to stop.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
            }

            HStack {
                Text("Saved automatically on this Mac. Screenshots stay in memory.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { NSApp.keyWindow?.close() }
                    .keyboardShortcut(.defaultAction)
            }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 620)
        .frame(maxHeight: .infinity)
        .onDisappear {
            recorder.stop()
            voicePreview.stopSpeaking(at: .immediate)
        }
    }
}
