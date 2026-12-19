import AppKit
import SwiftUI

/// The source determines which RGB values the user is inspecting. In particular,
/// a manual edit never changes the stored sample or the original captured pixels.
enum InspectionSource {
    case captured(CapturedResistorCrop, MagnifierTransform, ResultState)
    case decoded([BandColor], Bool)
    case sample(RGB?, BandRole)
    case standard(BandColor, BandRole)

    @MainActor
    func reading(at p: CGPoint, size: CGSize, scale: CGFloat, cache: PreviewPixels) -> ColorReading? {
        guard CGRect(origin: .zero, size: size).contains(p) else { return nil }
        switch self {
        case let .captured(crop, map, state):
            guard map.imageRect.contains(p) else { return nil }
            let pixel = map.pixel(p)
            guard let value = crop.sample(at: pixel) else { return nil }
            return ColorReading(value, role: state.bandRole(at: pixel, in: state.activeDirection))

        case let .decoded(colors, contrast):
            guard let value = cache.sample(at: p, size: size, scale: scale, colors: colors,
                                           highContrast: contrast) else { return nil }
            let layout = IllustrationLayout(size: size, count: colors.count)
            if let index = layout.band(at: p), colors[index] != .none, colors[index] != .unknown {
                return ColorReading(value, color: colors[index], role: BandRole.at(index, total: colors.count))
            }
            return ColorReading(value, role: nil)

        case let .sample(value, role):
            return value.map { ColorReading($0, role: role) }

        case let .standard(color, role):
            guard color != .unknown, color != .none,
                  let swatch = NSColor(color.swatch).usingColorSpace(.sRGB) else { return nil }
            let rgb = RGB(r: swatch.redComponent * 255, g: swatch.greenComponent * 255,
                          b: swatch.blueComponent * 255)
            return ColorReading(rgb, color: color, role: role)
        }
    }
}

/// Render the same SwiftUI artwork at backing resolution. No screen capture is
/// needed and the floating inspector itself can never contaminate the sample.
@MainActor
final class PreviewPixels {
    private struct Key: Equatable {
        let size: CGSize
        let scale: CGFloat
        let colors: [BandColor]
        let highContrast: Bool
    }
    private var key: Key?
    private var pixels: ImagePixels?

    func sample(at p: CGPoint, size: CGSize, scale: CGFloat, colors: [BandColor],
                highContrast: Bool) -> RGB? {
        let requested = Key(size: size, scale: scale, colors: colors, highContrast: highContrast)
        if requested != key {
            let art = ResistorIllustration(colors: colors, highContrastEdges: highContrast)
                .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: art)
            renderer.scale = scale
            guard let image = renderer.cgImage, let buffer = ImagePixels(image: image) else { return nil }
            pixels = buffer
            key = requested
        }
        guard let pixels else { return nil }
        let x = Int(p.x * scale), y = Int(p.y * scale)
        // Ignore the transparent margins and the soft shadow outside the part.
        guard x >= 0, y >= 0, x < pixels.width, y < pixels.height,
              pixels.bytes[4 * (y * pixels.width + x) + 3] >= 240 else { return nil }
        return pixels.color(x: x, y: y)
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
    private let preview = PreviewPixels()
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

    private func setInspecting(_ down: Bool) {
        guard down else {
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
            if let value = source.reading(at: local, size: sensor.bounds.size,
                                          scale: window.backingScaleFactor, cache: preview) {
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
