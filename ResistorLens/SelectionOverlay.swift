import AppKit

final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        (contentView as? SelectionOverlay)?.syncPointer()
    }

    override func resignKey() {
        (contentView as? SelectionOverlay)?.releasePointer()
        super.resignKey()
    }
}

/// The hotspot on the upper-left lead defines the exact selection position.
final class SelectionOverlay: NSView {
    var capturedFrame: CGImage?
    var onSelection: ((NSPoint, NSPoint) -> Void)?
    var onCancel: (() -> Void)?
    private var start: NSPoint?
    private var end: NSPoint?
    private var pointer: NSPoint?
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                                  .mouseEnteredAndExited, .mouseMoved, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    // Draw the pointer with the selection so AppKit cursor changes cannot
    // replace it during activation, modifier release, or a mouse drag.
    func syncPointer() {
        guard let window, window.isKeyWindow else { releasePointer(); return }
        movePointer(to: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func movePointer(to point: NSPoint) {
        guard window?.isKeyWindow == true, bounds.contains(point) else {
            releasePointer()
            return
        }
        if let pointer {
            setNeedsDisplay(Self.pointerRect(at: pointer))
        } else {
            NSCursor.hide()
        }
        pointer = point
        setNeedsDisplay(Self.pointerRect(at: point))
    }

    func releasePointer() {
        guard let pointer else { return }
        self.pointer = nil
        NSCursor.unhide()
        setNeedsDisplay(Self.pointerRect(at: pointer))
    }

    static func pointerRect(at point: NSPoint) -> NSRect {
        let cursor = ResistorPointer.manual
        let size = cursor.image.size
        // NSCursor measures its hotspot from the top left, NSView from the bottom left.
        return CGRect(x: point.x - cursor.hotSpot.x, y: point.y + cursor.hotSpot.y - size.height,
                      width: size.width, height: size.height)
    }

    override func mouseEntered(with event: NSEvent) { syncPointer() }
    override func mouseExited(with event: NSEvent) { releasePointer() }
    override func mouseMoved(with event: NSEvent) {
        movePointer(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        movePointer(to: point)
        start = point
        end = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        movePointer(to: point)
        end = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start, let window else { return }
        let end = convert(event.locationInWindow, from: nil)
        movePointer(to: end)
        let distance = hypot(end.x - start.x, end.y - start.y)
        if distance <= 15 { NSSound.beep(); return }
        let screenStart = window.convertPoint(toScreen: start)
        let screenEnd = window.convertPoint(toScreen: end)
        onSelection?(screenStart, screenEnd)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() }
        else { super.keyDown(with: event) }
    }

    // Lift the number off the sampled pixel, just like endpoint 1 in the magnifier.
    static func startBadge(at point: CGPoint, in bounds: CGRect) -> CGRect {
        let x = min(bounds.maxX - 13, max(bounds.minX + 13, point.x))
        let y = point.y + (point.y + 37 <= bounds.maxY ? 24 : -24)
        return CGRect(x: x - 10, y: y - 10, width: 20, height: 20)
    }

    private func drawStart(at point: CGPoint) {
        let rect = Self.startBadge(at: point, in: bounds)
        let stem = NSBezierPath()
        stem.move(to: point)
        stem.line(to: CGPoint(x: rect.midX, y: rect.midY))
        let badge = NSBezierPath(ovalIn: rect)
        let yellow = NSColor(calibratedRed: 1, green: 0.86, blue: 0.06, alpha: 1)
        NSColor.black.setStroke()
        stem.lineWidth = 4
        stem.stroke()
        yellow.setStroke()
        stem.lineWidth = 2
        stem.stroke()
        yellow.setFill()
        badge.fill()
        NSColor.black.setStroke()
        badge.lineWidth = 1.5
        badge.stroke()
        let label = NSAttributedString(string: "1", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .black), .foregroundColor: NSColor.black
        ])
        label.draw(at: CGPoint(x: rect.midX - label.size().width / 2, y: rect.midY - label.size().height / 2))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Match the exact still being sampled and keep the full overlay hittable.
        // The instruction plaque is the only shaded area.
        if let capturedFrame, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.interpolationQuality = .none
            context.draw(capturedFrame, in: bounds)
            context.restoreGState()
        }

        let instructions = "Drag from the START of the resistor colors to the END of the last band • Esc cancels"
        let font = NSFont.boldSystemFont(ofSize: 16)
        let width = (instructions as NSString).size(withAttributes: [.font: font]).width
        let scale = min(1, max(0.1, bounds.width - 48) / max(1, width))
        let title = NSAttributedString(string: instructions, attributes: [
            .font: NSFont.boldSystemFont(ofSize: font.pointSize * scale),
            .foregroundColor: NSColor.white
        ])
        let origin = NSPoint(x: (bounds.midX - title.size().width / 2).rounded(), y: bounds.maxY - 54)
        let plaque = CGRect(origin: origin, size: title.size()).insetBy(dx: -12, dy: -7)
        NSColor.black.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: plaque, xRadius: 8, yRadius: 8).fill()
        title.draw(at: origin)

        if let start, let end {
            let line = NSBezierPath()
            line.move(to: start)
            line.line(to: end)
            line.lineWidth = 4
            NSColor.systemCyan.setStroke()
            line.stroke()
            drawStart(at: start)
        }
        if let pointer {
            ResistorPointer.manual.image.draw(in: Self.pointerRect(at: pointer))
        }
    }
}
