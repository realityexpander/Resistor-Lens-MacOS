import AppKit
import SwiftUI

private struct HoverCard: View {
    let result: HoverReading
    let warn: Bool
    let spaceAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(result.reading.fullDescription)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
            HStack(spacing: 8) {
                Text(String(format: "%.1f%% confidence", result.confidence))
                    .font(.headline).foregroundStyle(.yellow)
                if result.adjustments > 0 {
                    Text("Auto-adjusted").font(.caption.bold())
                }
            }
            HStack(spacing: 4) {
                ForEach(result.colors.indices, id: \.self) { index in
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(result.colors[index].swatch)
                            .frame(width: 46, height: 15)
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.white, lineWidth: 1))
                        Text(result.colors[index].rawValue).font(.caption)
                    }
                }
            }
            if warn {
                Text("WARNING: LOW CONFIDENCE")
                    .font(.caption.bold()).foregroundStyle(.black)
                    .padding(4).background(.yellow, in: RoundedRectangle(cornerRadius: 4))
            }
            HStack {
                if spaceAvailable {
                    Text("Space").bold().padding(4).background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                    Text("Continue scanning")
                } else {
                    Text("Move to scan again")
                }
                Spacer(minLength: 8)
                Text("Esc  Cancel")
            }.font(.caption)
        }
        .fixedSize()
        .foregroundStyle(.white)
        .padding(12)
        .background(Color(red: 0.03, green: 0.09, blue: 0.17), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.85)))
        .accessibilityElement(children: .combine)
    }
}

/// Local coordinates follow the captured pixels: +x right, +y down.
/// The panel never receives clicks or steals keyboard focus from another app.
private final class RadarView: NSView {
    override var isFlipped: Bool { true }
    var radius = 0.0
    var angle = -Double.pi / 2
    var match: RadarMatch?

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.clear(bounds)
        c.translateBy(x: bounds.midX, y: bounds.midY)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        func ink(_ color: NSColor, _ width: CGFloat) {
            c.setStrokeColor(color.cgColor)
            c.setLineWidth(width)
        }
        func segment(_ a: CGPoint, _ b: CGPoint) {
            c.move(to: a)
            c.addLine(to: b)
            c.strokePath()
        }
        func disc(_ r: CGFloat) -> CGRect {
            CGRect(x: -r, y: -r, width: 2*r, height: 2*r)
        }
        c.saveGState()
        if let hit = match {
            c.translateBy(x: hit.offset.x, y: hit.offset.y)
            c.rotate(by: hit.angle)
            let w = hit.halfWidth + 3
            let frame = CGRect(x: -4, y: -w, width: hit.length + 8, height: w * 2)
            // Draw the shadow separately so its alpha is independent of the outline.
            ink(.black.withAlphaComponent(0.75), 1.5)
            c.stroke(frame.offsetBy(dx: 2 * sin(hit.angle), dy: 2 * cos(hit.angle)))
            ink(.white.withAlphaComponent(0.75), 1.5)
            c.stroke(frame)
            segment(.zero, CGPoint(x: hit.length, y: 0))
            let end = disc(5).offsetBy(dx: hit.length, dy: 0)
            c.setFillColor(NSColor.white.withAlphaComponent(0.75).cgColor)
            c.fillEllipse(in: end)
            ink(.black, 1.25)
            c.strokeEllipse(in: end)
            if hypot(hit.offset.x, hit.offset.y) > 6 {
                c.fillEllipse(in: disc(3))
                c.strokeEllipse(in: disc(3))
            }
        } else if radius > 1 {
            let r = radius
            c.setFillColor(NSColor.white.withAlphaComponent(0.50).cgColor)
            c.fillEllipse(in: disc(r))
            ink(.white.withAlphaComponent(0.75), 0.8)
            c.strokeEllipse(in: disc(r + 1))
            ink(.black, 1.25)
            c.strokeEllipse(in: disc(r))
            if r >= 18 {
                c.saveGState()
                ink(NSColor(calibratedRed: 0.02, green: 0.16, blue: 0.32, alpha: 0.72), 0.65)
                c.strokeEllipse(in: disc(r / 3))
                c.strokeEllipse(in: disc(2 * r / 3))
                c.setLineDash(phase: 0, lengths: [3, 3])
                segment(CGPoint(x: -r, y: 0), CGPoint(x: r, y: 0))
                segment(CGPoint(x: 0, y: -r), CGPoint(x: 0, y: r))
                c.restoreGState()
                let ticks = r > 60 ? 72 : 24
                for i in 0..<ticks {
                    let major = i % (ticks / 12) == 0
                    ink(.black.withAlphaComponent(0.87), major ? 1 : 0.5)
                    segment(CGPoint(x: r - (major ? 6 : 2.5), y: 0), CGPoint(x: r - 1, y: 0))
                    c.rotate(by: 2 * .pi / CGFloat(ticks))
                }
            }
            c.rotate(by: angle)
            c.clip(to: disc(r))
            for i in 0..<48 {
                let a = -Double(i) * .pi / 180
                let opacity = 0.62 * pow(1 - Double(i) / 48, 2)
                c.setFillColor(NSColor(calibratedRed: 0, green: 0.9, blue: 0.36, alpha: opacity).cgColor)
                c.move(to: .zero)
                c.addArc(center: .zero, radius: r - 1, startAngle: a - 0.022, endAngle: a, clockwise: false)
                c.closePath()
                c.fillPath()
            }
            let green = NSColor(calibratedRed: 0, green: 1, blue: 0.22, alpha: 1)
            c.setShadow(offset: .zero, blur: 7, color: green.cgColor)
            ink(green, 3.5)
            segment(.zero, CGPoint(x: r, y: 0))
            ink(NSColor(calibratedRed: 0.74, green: 1, blue: 0.73, alpha: 1), 1)
            segment(.zero, CGPoint(x: r, y: 0))
        }
        c.restoreGState()
    }
}

/// Anchor the cursor opposite the detected bands while a reading is visible.
/// Waiting on a result must not advance either the cursor or the search radius.
struct RadarSweep {
    private var referenceTime: Double
    private var referenceAngle = -Double.pi / 2
    private(set) var hold: (hit: RadarMatch, point: CGPoint)?

    init(start: Double) { referenceTime = start }

    func angle(at now: Double, spin: Double) -> Double {
        hold?.hit.angle ?? (referenceAngle + (now - referenceTime) * spin)
    }

    mutating func pause(on hit: RadarMatch, at point: CGPoint) {
        hold = (hit, point)
    }

    mutating func resume(at now: Double) {
        guard let hold else { return }
        referenceAngle = hold.hit.angle
        referenceTime = now
        self.hold = nil
    }
}

/// A separate small overlay follows the mouse during motion, dwell and search.
private final class RotorView: NSView {
    override var isFlipped: Bool { true }
    var angle: CGFloat = 0
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.clear(bounds)
        ResistorPointer.draw(in: c, at: CGPoint(x: bounds.midX, y: bounds.midY), angle: angle)
    }
}

@MainActor
final class HoverController: NSObject {
    private let settings: AppSettings
    private let paused: () -> Bool
    private let accessLost: () -> Void
    private let escape: (Bool) -> Void
    private let space: (Bool) -> Bool
    private var timer: Timer?
    private var currentTask: Task<Void, Never>?
    private var anchor: CGPoint?
    private var start = 0.0
    private var generation = 0
    private var started = false
    private var finished = false
    private var hits: [RadarMatch] = []
    private var sweep = RadarSweep(start: 0)
    private let pointer = RotorView(frame: CGRect(x: 0, y: 0, width: 84, height: 84))
    private lazy var pointerPanel: NSPanel = {
        let panel = makePanel()
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.setContentSize(pointer.bounds.size)
        panel.contentView = pointer
        return panel
    }()
    private var hiddenDisplay: CGDirectDisplayID?
    private let dial = RadarView(frame: .zero)
    private lazy var overlay = makePanel()
    private lazy var popup = makePanel()

    init(settings: AppSettings, paused: @escaping () -> Bool, escape: @escaping (Bool) -> Void,
         space: @escaping (Bool) -> Bool, accessLost: @escaping () -> Void) {
        self.settings = settings
        self.paused = paused
        self.escape = escape
        self.space = space
        self.accessLost = accessLost
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }

    func setRunning(_ running: Bool) {
        timer?.invalidate()
        timer = nil
        dismiss()
        if running {
            sweep = RadarSweep(start: ProcessInfo.processInfo.systemUptime)
            let t = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
            RunLoop.main.add(t, forMode: .common)
            timer = t
            tick(t)
        }
    }

    private func updatePointer(at point: CGPoint, on screen: NSScreen, angle: Double) {
        let display = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        if hiddenDisplay != display {
            if let old = hiddenDisplay { CGDisplayShowCursor(old) }
            hiddenDisplay = nil
            if let display, CGDisplayHideCursor(display) == .success { hiddenDisplay = display }
        }
        let origin = CGPoint(x: point.x - pointer.bounds.midX, y: point.y - pointer.bounds.midY)
        if pointerPanel.frame.origin != origin { pointerPanel.setFrameOrigin(origin) }
        if pointer.angle != angle + .pi {
            pointer.angle = angle + .pi
            pointer.needsDisplay = true
        }
        if !pointerPanel.isVisible {
            pointerPanel.orderFrontRegardless()
            escape(true)
        }
    }

    private func clearReading(at now: Double) {
        guard sweep.hold != nil else { return }
        _ = space(false)
        sweep.resume(at: now)
        popup.orderOut(nil)
        dial.match = nil
    }

    private func resetSearch() {
        generation &+= 1
        currentTask?.cancel()
        currentTask = nil
        anchor = nil
        clearReading(at: ProcessInfo.processInfo.systemUptime)
        hits.removeAll()
        started = false
        finished = false
        dial.radius = 0
        overlay.orderOut(nil)
    }

    func dismiss() {
        resetSearch()
        pointerPanel.orderOut(nil)
        if let display = hiddenDisplay {
            CGDisplayShowCursor(display)
            hiddenDisplay = nil
        }
        escape(false)
    }

    private var eligible: Bool {
        settings.hoverEnabled && !paused() && NSEvent.pressedMouseButtons == 0 &&
            (!settings.hoverRequiresKeys || NSEvent.modifierFlags.contains([.shift, .option]))
    }

    private func still(at p: CGPoint) -> Bool {
        let q = NSEvent.mouseLocation
        return hypot(q.x - p.x, q.y - p.y) <= 3
    }

    private var speed: Double { Double(settings.radarSpeed) }
    private var spin: Double { Double(settings.radarRPM) * .pi / 30 }

    func continueScanning() {
        guard eligible, let hold = sweep.hold, NSEvent.mouseLocation == hold.point else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Resume at the completed look-ahead radius, excluding time spent reading.
        start = now - hold.hit.arrival(speed: speed)
        clearReading(at: now)
    }

    @objc private func tick(_ timer: Timer) {
        guard settings.hoverEnabled, !paused() else {
            if pointerPanel.isVisible || anchor != nil || hiddenDisplay != nil { dismiss() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else {
            dismiss()
            return
        }
        // Keep the ordinary dwell tolerance for searches, but even a one-pixel
        // move from the position at which a reading appeared releases it.
        if let hold = sweep.hold, hold.point != point { resetSearch() }
        let angle = sweep.angle(at: now, spin: spin)
        updatePointer(at: point, on: screen, angle: angle)
        guard eligible else {
            if anchor != nil { resetSearch() }
            return
        }
        guard let anchor, still(at: anchor), screen.frame.contains(anchor) else {
            if self.anchor != nil { resetSearch() }
            self.anchor = point
            start = now + 0.28
            return
        }
        guard !finished, sweep.hold == nil, now >= start else { return }
        if !started {
            guard CGPreflightScreenCaptureAccess() else {
                setRunning(false)
                accessLost()
                return
            }
            started = true
            start = now
            let r = CGFloat(settings.radarRadius + 42)
            let frame = CGRect(x: anchor.x - r, y: anchor.y - r, width: r * 2, height: r * 2)
            overlay.setFrame(frame.intersection(screen.frame), display: false)
            let offset = overlay.frame
            let container = NSView(frame: CGRect(origin: .zero, size: offset.size))
            dial.removeFromSuperview()
            dial.frame = frame.offsetBy(dx: -offset.minX, dy: -offset.minY)
            container.addSubview(dial)
            overlay.contentView = container
            overlay.orderFrontRegardless()
            sample(anchor, screen)
        }
        let elapsed = max(0, now - start)
        if let next = hits.first, elapsed >= next.arrival(speed: speed) {
            hits.removeFirst()
            guard show(next, near: anchor, on: screen) else { return }
            sweep.pause(on: next, at: point)
            updatePointer(at: point, on: screen, angle: next.angle)
            dial.match = next
            dial.needsDisplay = true
        } else if currentTask == nil && elapsed >= Double(settings.radarRadius) / speed + 0.025 {
            finished = true
            overlay.orderOut(nil)
            popup.orderOut(nil)
        } else {
            dial.radius = min(Double(settings.radarRadius), elapsed * speed)
            dial.angle = angle
            dial.needsDisplay = true
        }
    }

    private func sample(_ point: CGPoint, _ screen: NSScreen) {
        let radius = settings.radarRadius
        let threshold = settings.radarThreshold
        let sensitivity = settings.hoverSensitivity
        let jitter = settings.radarJitter
        let r = CGFloat(radius + 20 + jitter)
        let region = CGRect(x: point.x - r, y: point.y - r, width: 2*r, height: 2*r)
            .integral.intersection(screen.frame)
        let cursor = CGPoint(x: point.x - region.minX, y: region.maxY - point.y)
        let version = generation
        currentTask = Task { [weak self] in
            defer { if self?.generation == version { self?.currentTask = nil } }
            do {
                let image = try await ScreenCapture.image(of: screen, region: region)
                try Task.checkCancellation()
                let scale = Double(image.width) / Double(region.width)
                let worker = Task.detached(priority: .userInitiated) {
                    // The detector returns one stop per component in confirmation order.
                    HoverDetector.matches(image: image, cursor: cursor, sensitivity: sensitivity,
                                          radius: radius, threshold: threshold, jitter: jitter, pixelScale: scale)
                }
                let matches = await withTaskCancellationHandler { await worker.value }
                    onCancel: { worker.cancel() }
                guard let self, self.generation == version, self.eligible, self.still(at: point) else { return }
                self.hits = matches
            } catch {
                guard let self, self.generation == version else { return }
                self.resetSearch()
                if ScreenCapture.accessDenied(error) {
                    self.setRunning(false)
                    self.accessLost()
                } else {
                    self.anchor = point
                    self.start = ProcessInfo.processInfo.systemUptime + 3
                }
            }
        }
    }

    private func show(_ hit: RadarMatch, near point: CGPoint, on screen: NSScreen) -> Bool {
        let result = hit.result
        let warn = result.weakestBand < settings.criticalBandThreshold ||
                   result.confidence < Double(settings.averageWarningThreshold)
        let host = NSHostingView(rootView: HoverCard(result: result, warn: warn, spaceAvailable: space(true)))
        let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let size = host.fittingSize
        for scale: CGFloat in [1, 0.86, 0.70, 0.55] {
            let scaled = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
            guard let frame = hit.placement(at: point, size: scaled, in: visible) else { continue }
            let container = NSView(frame: CGRect(origin: .zero, size: scaled))
            host.frame = CGRect(origin: .zero, size: scaled)
            host.bounds.size = size
            container.addSubview(host)
            popup.contentView = container
            popup.setFrame(frame, display: true)
            popup.orderFrontRegardless()
            return true
        }
        // Never intercept Space if the card could not fit on this display.
        _ = space(false)
        return false
    }
}
