import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Deterministic coordinate conversion for the source-image magnifier.
/// Kept separate from AppKit so it can be tested with command-line Swift.
struct CropGeometry {
    let midpointInPixels: CGPoint
    let rotationRadians: CGFloat
    let outputScale: CGFloat
    let outputWidth: Int
    let outputHeight: Int
    let scanStartX: CGFloat
    let scanEndX: CGFloat

    static func calculate(imagePixelSize: CGSize, screenFrame: CGRect,
                          from start: CGPoint, to end: CGPoint) -> CropGeometry? {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0,
              screenFrame.width > 0, screenFrame.height > 0 else { return nil }
        let pxPerPointX = imagePixelSize.width / screenFrame.width
        let pxPerPointY = imagePixelSize.height / screenFrame.height
        let p0 = CGPoint(x: (start.x - screenFrame.minX) * pxPerPointX,
                         y: (start.y - screenFrame.minY) * pxPerPointY)
        let p1 = CGPoint(x: (end.x - screenFrame.minX) * pxPerPointX,
                         y: (end.y - screenFrame.minY) * pxPerPointY)
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        let axisLength = hypot(dx, dy)
        guard axisLength >= 12, axisLength.isFinite else { return nil }

        let nativeWidth = max(110.0, axisLength * 1.50)
        let nativeHeight = max(76.0, axisLength * 0.55)
        let outputScale = min(1.0, 1100.0 / nativeWidth, 460.0 / nativeHeight)
        let outputWidth = max(1, Int((nativeWidth * outputScale).rounded()))
        let outputHeight = max(1, Int((nativeHeight * outputScale).rounded()))
        let lineFraction = min(1.0, axisLength * outputScale / CGFloat(outputWidth))

        return CropGeometry(midpointInPixels: CGPoint(x: (p0.x + p1.x) / 2,
                                                       y: (p0.y + p1.y) / 2),
                            rotationRadians: atan2(dy, dx),
                            outputScale: outputScale,
                            outputWidth: outputWidth,
                            outputHeight: outputHeight,
                            scanStartX: (1 - lineFraction) / 2,
                            scanEndX: (1 + lineFraction) / 2)
    }
}

/// Pixel coordinates in the upright, rotated crop. Origin is the top left,
/// matching SwiftUI and the row order of the RGBA sampling buffer.
struct ScanLine: Equatable {
    var start: CGPoint
    var end: CGPoint

    var isLongEnough: Bool { hypot(end.x - start.x, end.y - start.y) > 15 }
    /// Project a sampled pixel onto the scan axis to look up its band role.
    func fraction(at p: CGPoint) -> Double? {
        let dx = end.x - start.x, dy = end.y - start.y
        let squared = dx * dx + dy * dy
        guard squared > 0 else { return nil }
        let x = p.x - start.x, y = p.y - start.y
        guard abs(x * dy - y * dx) <= 0.3 * squared else { return nil }
        let t = (x * dx + y * dy) / squared
        return (0...1).contains(t) ? Double(t) : nil
    }

    var reversed: ScanLine { ScanLine(start: end, end: start) }
}

struct MagnifierTransform {
    let imageSize: CGSize
    let imageRect: CGRect
    let pan: CGSize

    init(imageSize: CGSize, viewport: CGSize, zoom: CGFloat, pan: CGSize) {
        self.imageSize = imageSize
        let fit = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        let width = imageSize.width * max(0, fit) * zoom
        let height = imageSize.height * max(0, fit) * zoom
        let dx = max(0, (width - viewport.width) / 2)
        let dy = max(0, (height - viewport.height) / 2)
        self.pan = CGSize(width: min(dx, max(-dx, pan.width)), height: min(dy, max(-dy, pan.height)))
        imageRect = CGRect(x: (viewport.width - width) / 2 + self.pan.width,
                           y: (viewport.height - height) / 2 + self.pan.height,
                           width: width, height: height)
    }

    /// Respect a saved zoom when both endpoint targets are visible. Old
    /// versions defaulted to 2× and clipped both handles on horizontal scans.
    static func initialZoom(image: CGSize, viewport: CGSize, line: ScanLine,
                            preferred: Double) -> Double {
        guard viewport.width > 0, viewport.height > 0 else { return 1 }
        var zoom = min(4.0, max(1.0, preferred))
        let bounds = CGRect(origin: .zero, size: viewport).insetBy(dx: 11, dy: 11)
        while zoom > 1 {
            let map = MagnifierTransform(imageSize: image, viewport: viewport, zoom: zoom, pan: .zero)
            if bounds.contains(map.position(line.start)) && bounds.contains(map.position(line.end)) {
                return zoom
            }
            zoom -= 0.25
        }
        return 1
    }

    /// Anchor a handle drag to its pixel, even when the user grabs the
    /// numbered tag instead of the small ring on the actual scan line.
    func translated(_ pixel: CGPoint, by delta: CGSize) -> CGPoint {
        let anchor = position(pixel)
        return self.pixel(CGPoint(x: anchor.x + delta.width, y: anchor.y + delta.height))
    }

    func position(_ pixel: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + pixel.x * imageRect.width / imageSize.width,
                y: imageRect.minY + pixel.y * imageRect.height / imageSize.height)
    }

    func pixel(_ position: CGPoint) -> CGPoint {
        let x = (position.x - imageRect.minX) * imageSize.width / max(1, imageRect.width)
        let y = (position.y - imageRect.minY) * imageSize.height / max(1, imageRect.height)
        return CGPoint(x: min(imageSize.width - 1, max(0, x)),
                       y: min(imageSize.height - 1, max(0, y)))
    }
}
