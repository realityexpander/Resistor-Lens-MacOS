import AppKit
import SwiftUI

/// The source determines which RGB values the user is inspecting. In particular,
/// a manual edit never changes the stored sample or the original captured pixels.
enum InspectionSource {
    case captured(CapturedResistorCrop, MagnifierTransform, ResultState)
    case decoded([BandColor])
    case swatch(ColorReading?)

    @MainActor
    func reading(at p: CGPoint, size: CGSize) -> ColorReading? {
        guard CGRect(origin: .zero, size: size).contains(p) else { return nil }
        switch self {
        case let .captured(crop, map, state):
            guard map.imageRect.contains(p) else { return nil }
            let pixel = map.pixel(p)
            guard let value = crop.sample(at: pixel) else { return nil }
            return ColorReading(value, role: state.bandRole(at: pixel, in: state.activeDirection))

        case let .decoded(colors):
            let layout = IllustrationLayout(size: size, count: colors.count)
            guard let index = layout.band(at: p) else { return nil }
            return ColorReading.standard(colors[index], role: BandRole.at(index, total: colors.count))

        case let .swatch(reading):
            return reading
        }
    }
}

/// Passive overlays supply local coordinates even during zoom, resize and
/// scrolling. They share one event monitor, timer and popup per result window.
struct ColorInspector: NSViewRepresentable {
    let session: InspectionSession
    let source: InspectionSource

    func makeNSView(context: Context) -> Sensor {
        let sensor = Sensor(frame: .zero)
        sensor.session = session
        return sensor
    }

    func updateNSView(_ sensor: Sensor, context: Context) {
        sensor.source = source
    }

    static func dismantleNSView(_ sensor: Sensor, coordinator: ()) {
        sensor.session?.remove(sensor)
        sensor.session = nil
        sensor.source = nil
    }

    final class Sensor: NSView {
        weak var session: InspectionSession?
        var source: InspectionSource?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { session?.remove(self) }
            else { session?.add(self) }
        }
    }
}

@MainActor
final class InspectionSession {
    private let sensors = NSHashTable<ColorInspector.Sensor>.weakObjects()
    private var monitor: Any?
    private var timer: Timer?
    private var panel: NSPanel?
    private let readout = ColorInformationView(frame: CGRect(origin: .zero, size: ColorPlot.size))

    func add(_ sensor: ColorInspector.Sensor) {
        sensors.add(sensor)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved,
                      .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .flagsChanged || self.timer == nil {
                self.setInspecting(event.modifierFlags.contains(.option))
            } else if event.type != .mouseMoved {
                self.hide()
            }
            return event
        }
        setInspecting(NSEvent.modifierFlags.contains(.option))
    }

    func remove(_ sensor: ColorInspector.Sensor) {
        sensors.remove(sensor)
        if sensors.allObjects.isEmpty { stop() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        setInspecting(false)
        panel = nil
    }

    var menuOpen = false {
        didSet { if menuOpen { setInspecting(false) } }
    }

    private func setInspecting(_ down: Bool) {
        guard down && !menuOpen else {
            timer?.invalidate()
            timer = nil
            hide()
            return
        }
        if timer == nil {
            let poll = Timer(timeInterval: 1.0 / 45, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(poll, forMode: .common)
            timer = poll
        }
        refresh()
    }

    private func hide() {
        if panel?.isVisible == true { panel?.orderOut(nil) }
    }

    /// Resolve only the visible part of each sensor in the active result window.
    func reading(in window: NSWindow, at point: CGPoint, optionDown: Bool,
                 mouseDown: Bool) -> ColorReading? {
        guard optionDown, !mouseDown else { return nil }
        for sensor in sensors.allObjects where sensor.window === window && !sensor.isHiddenOrHasHiddenAncestor {
            let local = sensor.convert(point, from: nil)
            // For non-clipping AppKit views visibleRect can span their entire
            // parent. Test both rectangles so an adjacent chip cannot win.
            guard sensor.bounds.contains(local), sensor.visibleRect.contains(local),
                  let source = sensor.source else { continue }
            if let value = source.reading(at: local, size: sensor.bounds.size) {
                return value
            }
        }
        return nil
    }

    private func refresh() {
        guard NSEvent.modifierFlags.contains(.option), let key = NSApp.keyWindow,
              key.isVisible, NSApp.isActive else { setInspecting(false); return }
        let cursor = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }),
              let value = reading(in: key, at: key.convertPoint(fromScreen: cursor),
                                  optionDown: true, mouseDown: NSEvent.pressedMouseButtons != 0)
        else { hide(); return }

        let frame = ColorPlot.frame(near: cursor, in: screen.visibleFrame)
        let tip: NSPanel
        if let panel { tip = panel }
        else {
            tip = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                          backing: .buffered, defer: false)
            tip.ignoresMouseEvents = true
            tip.isOpaque = false
            tip.hasShadow = true
            tip.backgroundColor = .clear
            tip.hidesOnDeactivate = true
            tip.level = .popUpMenu
            tip.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
            tip.contentView = readout
            panel = tip
        }
        if readout.reading != value { readout.reading = value }
        if tip.frame.origin != frame.origin { tip.setFrameOrigin(frame.origin) }
        if !tip.isVisible { tip.orderFrontRegardless() }
    }
}
