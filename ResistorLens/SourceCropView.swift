import AppKit
import SwiftUI

struct SourceCropView: View {
    let crop: CapturedResistorCrop
    @ObservedObject var state: ResultState
    @ObservedObject var settings: AppSettings

    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @State private var draft: ScanLine?
    @State private var dragMode: DragMode?
    @State private var tooShort = false

    private enum DragMode {
        case start(ScanLine), end(ScanLine), redraw(CGPoint), pan(CGSize)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let map = MagnifierTransform(imageSize: crop.pixelSize, viewport: proxy.size,
                                             zoom: zoom, pan: pan)
                let line = draft ?? state.scanLine
                let a = map.position(line.start)
                let b = map.position(line.end)
                ZStack(alignment: .topLeading) {
                    Color(nsColor: .textBackgroundColor)
                    Image(decorative: crop.image, scale: 1)
                        .resizable()
                        .interpolation(settings.sharpPixels ? .none : .high)
                        .frame(width: map.imageRect.width, height: map.imageRect.height)
                        .position(x: map.imageRect.midX, y: map.imageRect.midY)
                    if settings.showScanLine {
                        Path { path in
                            path.move(to: a)
                            path.addLine(to: b)
                        }
                        .stroke(.cyan, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [6, 4]))
                        .shadow(color: .black, radius: 1)
                    }
                    handle(1, at: a, viewport: proxy.size, color: .yellow)
                    handle(2, at: b, viewport: proxy.size, color: .cyan)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.3)))
                .overlay {
                    ColorInspector(session: state.inspection, source: .captured(crop, map, state))
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(drag(in: map, viewport: proxy.size))
                .onTapGesture(count: 2, perform: fit)
                .onDisappear { state.cancelPreview() }
                .onAppear {
                    zoom = MagnifierTransform.initialZoom(image: crop.pixelSize, viewport: proxy.size,
                                                          line: line, preferred: settings.defaultZoom)
                }
            }
            .frame(height: 150)
            .accessibilityLabel("Captured resistor magnifier")
            .accessibilityHint("Drag 1 or 2 to decode live. Hold Option over the image to inspect a color.")

            HStack(spacing: 8) {
                Text("Zoom")
                Slider(value: $zoom, in: 1...4, step: 0.25)
                    .accessibilityLabel("Magnification")
                    .onChange(of: zoom) { _, _ in pan = .zero }
                Text(String(format: "%.2f×", zoom)).monospacedDigit()
                Button("Fit", action: fit)
            }
            .font(.caption)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    endpointButtons
                    displayOptions
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) {
                    endpointButtons
                    displayOptions
                }
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.caption)
            if tooShort {
                Label("Draw a longer line. The previous reading is still shown.", systemImage: "info.circle")
                    .font(.caption.bold())
            } else {
                Text("Drag 1 or 2 or draw a line for live readings. Press F to flip the endpoints. Hold Option to inspect a color. Option-drag to pan. Double-click to fit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var endpointButtons: some View {
        HStack(spacing: 8) {
            Button("Flip 1 and 2") {
                state.reverse()
                tooShort = false
            }
            .keyboardShortcut("f", modifiers: [])
            .help("Swap endpoints and reverse the band order (F)")
            Button("Reset Line") {
                state.remeasure(crop.originalLine)
                tooShort = false
                fit()
            }
        }
        .disabled(dragMode != nil)
    }

    private var displayOptions: some View {
        HStack(spacing: 8) {
            Toggle("Scan line", isOn: $settings.showScanLine)
            Toggle("Sharp pixels", isOn: $settings.sharpPixels)
        }
    }

    private func fit() {
        pan = .zero
        zoom = 1
    }

    private func tag(_ number: Int, at point: CGPoint, viewport: CGSize) -> CGPoint {
        let above = number == 1 ? point.y >= 37 : point.y > viewport.height - 37
        let x = min(viewport.width - 13, max(13, point.x))
        return CGPoint(x: x, y: point.y + (above ? -24 : 24))
    }

    @ViewBuilder private func handle(_ number: Int, at point: CGPoint, viewport: CGSize, color: Color) -> some View {
        if CGRect(origin: .zero, size: viewport).contains(point) {
            let center = tag(number, at: point, viewport: viewport)
            Path { path in
                path.move(to: center)
                path.addLine(to: CGPoint(x: point.x, y: point.y + (center.y > point.y ? 4 : -4)))
            }
            .stroke(color, lineWidth: 2)
            .shadow(color: .black, radius: 1)
            Circle().stroke(color, lineWidth: 2)
                .overlay(Circle().stroke(.black, lineWidth: 1).padding(-1.5))
                .frame(width: 8, height: 8)
                .position(point)
            Text("\(number)")
                .font(.system(size: 12, weight: .black))
                .foregroundStyle(.black)
                .frame(width: 20, height: 20)
                .background(color, in: Circle())
                .overlay(Circle().stroke(.black, lineWidth: 1.5))
                .overlay(Circle().stroke(.white, lineWidth: 1).padding(-1.5))
                .position(center)
                .accessibilityLabel(number == 1 ? "1, start band" : "2, end band")
        }
    }

    private func drag(in map: MagnifierTransform, viewport: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2).onChanged { value in
            let line = state.scanLine
            if dragMode == nil {
                tooShort = false
                if NSEvent.modifierFlags.contains(.option) {
                    dragMode = .pan(map.pan)
                } else {
                    let start = value.startLocation
                    func distance(_ number: Int, _ pixel: CGPoint) -> CGFloat {
                        let p = map.position(pixel)
                        guard CGRect(origin: .zero, size: viewport).contains(p) else { return .infinity }
                        let label = tag(number, at: p, viewport: viewport)
                        return min(hypot(start.x - p.x, start.y - p.y),
                                   hypot(start.x - label.x, start.y - label.y))
                    }
                    let d1 = distance(1, line.start)
                    let d2 = distance(2, line.end)
                    if min(d1, d2) <= 15 {
                        dragMode = d1 <= d2 ? .start(line) : .end(line)
                    } else if map.imageRect.contains(start) {
                        dragMode = .redraw(map.pixel(start))
                    } else { return }
                }
            }
            switch dragMode {
            case .start(let line):
                draft = ScanLine(start: map.translated(line.start, by: value.translation), end: line.end)
            case .end(let line):
                draft = ScanLine(start: line.start, end: map.translated(line.end, by: value.translation))
            case .redraw(let start):
                draft = ScanLine(start: start, end: map.pixel(value.location))
            case .pan(let origin):
                let proposed = CGSize(width: origin.width + value.translation.width,
                                      height: origin.height + value.translation.height)
                pan = MagnifierTransform(imageSize: crop.pixelSize, viewport: viewport,
                                         zoom: zoom, pan: proposed).pan
            case nil: break
            }
            if let draft { state.preview(draft) }
        }
        .onEnded { _ in
            if let draft {
                tooShort = !draft.isLongEnough
                state.remeasure(draft)
            }
            draft = nil
            dragMode = nil
        }
    }
}
