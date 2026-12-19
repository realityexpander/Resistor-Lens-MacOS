import AppKit
import SwiftUI

private struct HoverCard: View {
    let result: HoverReading
    let warn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(result.reading.fullDescription)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit()
            HStack(spacing: 3) {
                ForEach(result.colors.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(result.colors[index].swatch)
                        .frame(width: 13, height: 19)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 1))
                        .accessibilityLabel(result.colors[index].rawValue)
                }
                Text(String(format: "%.1f%% confidence", result.confidence))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .padding(.leading, 5)
            }
            if warn {
                Text("WARNING: LOW CONFIDENCE")
                    .font(.caption.bold())
                    .foregroundStyle(.black)
                    .padding(4)
                    .background(Color.yellow, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .fixedSize()
        .foregroundStyle(.white)
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(Color(red: 0.05, green: 0.10, blue: 0.17), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.8)))
        .accessibilityElement(children: .combine)
    }
}

/// A single in-flight capture at most. Pointer motion invalidates the result
/// immediately, even if ScreenCaptureKit is still completing the last request.
@MainActor
final class HoverController: NSObject {
    private let settings: AppSettings
    private let paused: () -> Bool
    private let accessLost: () -> Void
    private var timer: Timer?
    private var currentTask: Task<Void, Never>?
    private var anchor: CGPoint?
    private var nextScan: TimeInterval = 0
    private var generation = 0
    private var popup: NSPanel?

    init(settings: AppSettings, paused: @escaping () -> Bool, accessLost: @escaping () -> Void) {
        self.settings = settings
        self.paused = paused
        self.accessLost = accessLost
    }

    func setRunning(_ running: Bool) {
        timer?.invalidate()
        timer = nil
        dismiss()
        if running {
            let timer = Timer(timeInterval: 0.09, target: self, selector: #selector(tick(_:)), userInfo: nil, repeats: true)
            timer.tolerance = 0.015
            RunLoop.main.add(timer, forMode: .default)
            self.timer = timer
        }
    }

    func dismiss() {
        anchor = nil
        generation &+= 1
        currentTask?.cancel()
        popup?.orderOut(nil)
    }

    private var eligible: Bool {
        settings.hoverEnabled && !paused() && NSEvent.pressedMouseButtons == 0 &&
            (!settings.hoverRequiresKeys || NSEvent.modifierFlags.contains([.shift, .option]))
    }

    @objc private func tick(_ timer: Timer) {
        guard eligible else {
            if anchor != nil { dismiss() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let point = NSEvent.mouseLocation
        guard let anchor, hypot(point.x - anchor.x, point.y - anchor.y) <= 3 else {
            dismiss()
            self.anchor = point
            nextScan = now + 0.28
            return
        }
        guard now >= nextScan, currentTask == nil,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        guard CGPreflightScreenCaptureAccess() else {
            setRunning(false)
            accessLost()
            return
        }
        let frame = screen.frame
        let side = min(640, frame.width, frame.height)
        let x = max(frame.minX, min(point.x - side / 2, frame.maxX - side))
        let y = max(frame.minY, min(point.y - side / 2, frame.maxY - side))
        let region = CGRect(x: x.rounded(), y: y.rounded(), width: side, height: side)
        let cursor = CGPoint(x: point.x - region.minX, y: region.maxY - point.y)
        let version = generation
        let sensitivity = settings.hoverSensitivity
        currentTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.currentTask = nil
                self.nextScan = max(self.nextScan, ProcessInfo.processInfo.systemUptime + (self.generation == version ? 1 : 0))
            }
            do {
                let image = try await ScreenCapture.image(of: screen, region: region)
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .utility) {
                    HoverDetector.detect(image: image, cursor: cursor, sensitivity: sensitivity)
                }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                let current = NSEvent.mouseLocation
                guard self.generation == version, self.eligible, !Task.isCancelled,
                      hypot(current.x - point.x, current.y - point.y) <= 3 else { return }
                if let result {
                    self.show(result, near: current, on: screen)
                } else {
                    self.popup?.orderOut(nil)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.popup?.orderOut(nil)
                if ScreenCapture.accessDenied(error) {
                    self.setRunning(false)
                    self.accessLost()
                } else {
                    self.nextScan = ProcessInfo.processInfo.systemUptime + 3
                }
            }
        }
    }

    private func show(_ result: HoverReading, near point: CGPoint, on screen: NSScreen) {
        let panel: NSPanel
        if let popup {
            panel = popup
        } else {
            panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            panel.ignoresMouseEvents = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .popUpMenu
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            popup = panel
        }
        let warn = result.weakestBand < settings.criticalBandThreshold ||
                   result.confidence < Double(settings.averageWarningThreshold)
        let host = NSHostingView(rootView: HoverCard(result: result, warn: warn))
        let size = host.fittingSize
        let visible = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let right = point.x + 18
        let bottom = point.y - 15 - size.height
        let x = right + size.width <= visible.maxX ? right : point.x - 18 - size.width
        let y = bottom >= visible.minY ? bottom : point.y + 19
        let origin = CGPoint(x: max(visible.minX, min(x, visible.maxX - size.width)),
                             y: max(visible.minY, min(y, visible.maxY - size.height)))
        panel.contentView = host
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }
}
