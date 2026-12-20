import AppKit
import SwiftUI
import CoreGraphics
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let settings = AppSettings()
    private let resultFrameName = "ResistorLensResultFrame"
    private var statusItem: NSStatusItem?
    private var readMenuItem: NSMenuItem?
    private var hoverItem: NSMenuItem?
    private var hover: HoverController?
    private var hoverSubscription: AnyCancellable?
    private var guideWindow: EscapeClosingPanel?
    private var menuOpen = false
    private var preferencesKeyMonitor: Any?
    private var hotKey: GlobalHotKey?
    private var selectionWindow: NSWindow?
    private var resultWindow: EscapeClosingPanel?
    private var settingsWindow: EscapeClosingPanel?
    private var retainedResult: ResultState?
    private var isCapturing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // menu-bar utility; no Dock icon
        installApplicationMenu()
        // A menu-bar-only accessory may not expose the usual app menu in all
        // contexts, so recognize ⌘, locally whenever Resistor Radar is active.
        // This is NOT a global override of another application's ⌘, shortcut.
        preferencesKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if (event.keyCode == 43 || event.charactersIgnoringModifiers == ",") && flags == .command {
                self?.showSettings()
                return nil
            }
            if let self, let panel = self.resultWindow, panel.isKeyWindow,
               event.window === panel, !self.menuOpen, NSEvent.pressedMouseButtons == 0,
               self.retainedResult?.handleBandShortcut(event) == true {
                return nil
            }
            return event
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = SchematicIcon.menu
        let menu = NSMenu()
        menu.delegate = self
        let read = NSMenuItem(title: "Read resistor", action: #selector(startFromMenu), keyEquivalent: "")
        read.target = self
        menu.addItem(read)
        readMenuItem = read

        let hoverItem = NSMenuItem(title: "Hover Detect", action: #selector(toggleHover), keyEquivalent: "")
        hoverItem.target = self
        menu.addItem(hoverItem)
        self.hoverItem = hoverItem
        menu.addItem(.separator())
        let permissions = NSMenuItem(title: "Screen Recording Access…", action: #selector(showPermissionGuide),
                                     keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)

        let preferences = NSMenuItem(title: "Settings…", action: #selector(showSettings),
                                     keyEquivalent: ",")
        preferences.keyEquivalentModifierMask = [.command]
        preferences.target = self
        menu.addItem(preferences)
        menu.addItem(.separator())

        let help = NSMenuItem(title: "How to use", action: #selector(showInstructions),
                              keyEquivalent: "")
        help.target = self
        menu.addItem(help)
        let quit = NSMenuItem(title: "Quit Resistor Radar", action: #selector(quitApp),
                              keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        let about = NSMenuItem(title: "About Resistor Radar", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.insertItem(about, at: menu.items.count - 1)
        item.menu = menu
        statusItem = item

        hotKey = GlobalHotKey { [weak self] action in
            switch action {
            case .read: self?.startCapture()
            case .hover: self?.toggleHover()
            }
        }
        hotKey?.continueRadar = { [weak self] in self?.hover?.continueScanning() }
        hotKey?.cancelRadar = { [weak self] in
            self?.hover?.setRunning(false)
            self?.settings.hoverEnabled = false
        }
        registerShortcuts()

        hover = HoverController(settings: settings, paused: { [weak self] in
            guard let self else { return true }
            return self.menuOpen || self.isCapturing || self.selectionWindow != nil ||
                   self.resultWindow != nil || self.settingsWindow != nil || self.guideWindow != nil ||
                   NSApp.modalWindow != nil
        }, escape: { [weak self] enabled in
            self?.hotKey?.enableEscape(enabled)
        }, space: { [weak self] enabled in
            guard let self else { return false }
            return self.hotKey?.enableSpace(enabled, holdingModifiers: self.settings.hoverRequiresKeys) ?? false
        }, accessLost: { [weak self] in
            self?.settings.captureVerified = false
            self?.settings.hoverEnabled = false
            self?.showPermissionGuide()
        })
        hoverSubscription = settings.$hoverEnabled.removeDuplicates()
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.updateHover() }
        // A v8 user may have allowed Screen Recording without completing
        // macOS's separate direct-access confirmation. Resume after relaunch.
        if !CGPreflightScreenCaptureAccess() { settings.captureVerified = false }
        if !settings.captureVerified { showPermissionGuide() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        hover?.dismiss()
    }

    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    @objc private func toggleHover() { settings.hoverEnabled.toggle() }

    private func updateHover() {
        hoverItem?.state = settings.hoverEnabled ? .on : .off
        let enabled = settings.hoverEnabled && guideWindow == nil
        if enabled && (!settings.captureVerified || !CGPreflightScreenCaptureAccess()) {
            settings.captureVerified = false
            hover?.setRunning(false)
            showPermissionGuide()
            return
        }
        hover?.setRunning(enabled)
    }

    @objc private func showPermissionGuide() {
        if let guideWindow {
            NSApp.activate(ignoringOtherApps: true)
            guideWindow.makeKeyAndOrderFront(nil)
            return
        }
        hover?.setRunning(false)
        let panel = EscapeClosingPanel(contentRect: CGRect(x: 0, y: 0, width: 498, height: 350),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Resistor Radar • Screen Recording"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        let guide = PermissionGuide(settings: settings, close: { [weak panel] in panel?.close() })
        let host = NSHostingView(rootView: guide)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.center()
        guideWindow = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func installApplicationMenu() {
        // When Resistor Radar is active, ⌘, opens Settings via macOS's ordinary
        // application menu. The menu-bar item remains accessible at all times.
        let main = NSMenu(title: "Main")
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Resistor Radar")
        let preferences = NSMenuItem(title: "Settings…", action: #selector(showSettings),
                                     keyEquivalent: ",")
        preferences.keyEquivalentModifierMask = [.command]
        preferences.target = self
        appMenu.addItem(preferences)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Resistor Radar", action: #selector(quitApp),
                              keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        main.addItem(appItem)
        appItem.submenu = appMenu
        NSApp.mainMenu = main
    }

    func applicationWillTerminate(_ notification: Notification) {
        if selectionWindow != nil { closeSelection() }
        hover?.setRunning(false)
        hoverSubscription?.cancel()
        if let preferencesKeyMonitor { NSEvent.removeMonitor(preferencesKeyMonitor) }
        if settings.rememberResultWindow, let resultWindow {
            resultWindow.saveFrame(usingName: resultFrameName)
        }
    }

    @objc private func startFromMenu() { startCapture() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func showSettings() {
        hover?.dismiss()
        settings.refreshLoginItemStatus()
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let content = SettingsView(settings: settings,
                                   registerShortcut: { [weak self] action, proposed in
                                       guard let self else { return "App is unavailable." }
                                       return self.changeShortcut(action, to: proposed)
                                   },
                                   recordingChanged: { [weak self] recording in
                                       if recording { self?.hotKey?.suspend() }
                                       else { self?.registerShortcuts() }
                                   })
        let panel = content.makePanel()
        panel.delegate = self
        panel.center()
        panel.setFrameAutosaveName("ResistorRadarSettings")
        settingsWindow = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func registerShortcuts() {
        for action in ShortcutAction.allCases {
            hotKey?.register(settings.shortcut(for: action), for: action)
        }
        updateShortcutDisplay()
    }

    private func changeShortcut(_ action: ShortcutAction, to proposed: ShortcutSpec) -> String? {
        guard proposed.isValid else { return "Choose at least two modifiers and a letter or number." }
        let other: ShortcutAction = action == .read ? .hover : .read
        guard proposed != settings.shortcut(for: other) else {
            return "\(proposed.displayName) already controls \(other.title). Choose a different shortcut."
        }
        guard let hotKey else { return "Global shortcut service could not start." }
        let status = hotKey.register(proposed, for: action)
        guard status == noErr else {
            return "macOS could not register \(proposed.displayName) (error \(status)). Choose another combination."
        }
        settings.saveRegisteredShortcut(proposed, for: action)
        updateShortcutDisplay()
        return nil
    }

    private func updateShortcutDisplay() {
        settings.shortcutAvailable = hotKey?.isRegistered(.read) == true
        settings.hoverShortcutAvailable = hotKey?.isRegistered(.hover) == true
        let manual = settings.shortcutAvailable ? settings.activationShortcut.displayName : "shortcut unavailable"
        let automatic = settings.hoverShortcutAvailable ? settings.hoverShortcut.displayName : "shortcut unavailable"
        statusItem?.button?.toolTip = "Read resistor \(manual)  •  Hover Detect \(automatic)"
        readMenuItem?.title = "Read resistor (\(manual))"
        hoverItem?.title = "Hover Detect (\(automatic))"
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func showInstructions() {
        let alert = NSAlert()
        alert.messageText = "Resistor Radar"
        alert.informativeText = """
        Press \(settings.activationShortcut.displayName) and drag from the start of the resistor colors to the end of the last band. Drag 1 or 2 for live readings. Select a reading to use it for the preview, band editor, Copy and Speak. Press A for Auto or 4, 5 or 6 to set the band count. Press ⌘ plus a band number to open its color menu. Use 0–9 for colors, U for Uncertain, G for Gold, S for Silver or N for None where available. Esc dismisses the menu. In the result window, press F to flip the endpoints, S to speak, ⌘C to copy, or T to try again. Hold Option over the captured image, decoded resistor or either band swatch to inspect a color. Option-drag the captured image to pan.

        Press \(settings.hoverShortcut.displayName) to start Hover Detect. Place the cursor point at either end of the resistor body. The beam looks along the body, across all the bands. A reading must exceed \(settings.radarThreshold)% average confidence.

        The cursor pauses when a reading appears. Press Space to continue scanning from that match, or move the mouse to start a new search. Esc stops the radar. Adjust speed, radius and confidence in Settings (⌘,).

        Esc cancels the selection or closes the result.
        """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func startCapture() {
        guard selectionWindow == nil && !isCapturing else { return }
        guard guideWindow == nil, settings.captureVerified, CGPreflightScreenCaptureAccess() else {
            showPermissionGuide()
            return
        }
        hover?.dismiss()
        resultWindow?.close()
        let position = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(position) }) ?? NSScreen.main else {
            showError("No display found", "Move the pointer onto an active display and try again.")
            return
        }

        isCapturing = true
        Task { @MainActor [weak self] in
            do {
                let captured = try await ScreenCapture.image(of: screen)
                self?.isCapturing = false
                self?.showSelection(screen: screen, image: captured)
            } catch {
                self?.isCapturing = false
                if ScreenCapture.accessDenied(error) {
                    self?.settings.captureVerified = false
                    self?.showPermissionGuide()
                    return
                }
                self?.showError("Screen capture failed", "\(error.localizedDescription)\n\nCheck Screen Recording permission in System Settings.")
            }
        }
    }

    @MainActor private func showSelection(screen: NSScreen, image: CGImage) {
        let overlay = SelectionWindow(contentRect: screen.frame, styleMask: .borderless,
                               backing: .buffered, defer: false)
        overlay.level = .screenSaver
        overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = false
        overlay.acceptsMouseMovedEvents = true

        let view = SelectionOverlay(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.capturedFrame = image
        view.onCancel = { [weak self] in self?.closeSelection() }
        view.onSelection = { [weak self] start, end in
            guard let self else { return }
            self.closeSelection()
            let crop = ResistorCrop.make(image: image, screenFrame: screen.frame,
                                         from: start, to: end)
            // The original line and every adjustment sample the same displayed pixels.
            let preferred = self.settings.preferredBandCount
            let detection = crop.map { $0.detect($0.originalLine, preferredCount: preferred) } ??
                ColorBandDetector.detect(image: image, screenFrame: screen.frame, from: start, to: end,
                                         preferredCount: preferred)
            self.showResult(detection, crop: crop, on: screen, near: end)
        }
        overlay.contentView = view
        selectionWindow = overlay
        overlay.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeFirstResponder(view)
        view.syncPointer()
    }

    @MainActor private func closeSelection() {
        (selectionWindow?.contentView as? SelectionOverlay)?.releasePointer()
        selectionWindow?.orderOut(nil)
        selectionWindow = nil
        NSCursor.arrow.set()
    }

    @MainActor private func showResult(_ detection: DetectionResult,
                                       crop: CapturedResistorCrop?,
                                       on screen: NSScreen,
                                       near point: CGPoint) {
        let state = ResultState(detection: detection, crop: crop,
                                preferredBandCount: settings.preferredBandCount,
                                speechSettings: settings)
        retainedResult = state
        let content = ResultView(state: state, settings: settings,
                                 rescan: { [weak self] in self?.startCapture() },
                                 showSettings: { [weak self] in self?.showSettings() })
        let hosting = NSHostingView(rootView: content)
        let windowSize = NSSize(width: 820, height: 790)
        let panel = EscapeClosingPanel(contentRect: CGRect(origin: .zero, size: windowSize),
                                       styleMask: [.titled, .closable, .resizable],
                                       backing: .buffered, defer: false)
        panel.title = "Resistor Radar"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = hosting
        panel.contentMinSize = NSSize(width: 710, height: 620)
        panel.contentMaxSize = NSSize(width: 1200, height: 1200)
        // AppKit persists the full frame (position and size) in UserDefaults.
        // Save only on close so the user can disable remembering at any time.
        let restored = settings.rememberResultWindow && panel.setFrameUsingName(resultFrameName)
        if !restored || !NSScreen.screens.contains(where: {
            let visiblePart = $0.visibleFrame.intersection(panel.frame)
            return visiblePart.width >= 200 && visiblePart.height >= 150
        }) {
            let visible = screen.visibleFrame
            let x = max(visible.minX, min(point.x + 20, visible.maxX - windowSize.width))
            let y = max(visible.minY, min(point.y - windowSize.height / 2,
                                         visible.maxY - windowSize.height))
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        resultWindow = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if settings.automaticallySpeak { state.speakResult() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let panel = notification.object as? NSWindow, panel === resultWindow {
            retainedResult?.dismissBandMenu()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === guideWindow {
            guideWindow = nil
            if !CGPreflightScreenCaptureAccess() { settings.captureVerified = false }
            if !settings.captureVerified { settings.hoverEnabled = false }
            updateHover()
        }
        if window === resultWindow {
            retainedResult?.inspection.stop()
            if settings.rememberResultWindow { window.saveFrame(usingName: resultFrameName) }
            resultWindow = nil
            retainedResult = nil // release the captured crop when result closes
        }
        if window === settingsWindow { settingsWindow = nil }
    }

    private func showError(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
