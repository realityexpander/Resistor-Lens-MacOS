import AppKit
import ScreenCaptureKit

/// One still image per request. Hover keeps native pixels inside a small region.
/// No screenshots are written to disk or transmitted.
enum ScreenCapture {
    enum CaptureError: LocalizedError {
        case displayNotFound
        var errorDescription: String? { "Could not locate the display under the pointer." }
    }

    static func accessDenied(_ error: Error) -> Bool {
        if !CGPreflightScreenCaptureAccess() { return true }
        return (error as? SCStreamError)?.code == .userDeclined
    }

    /// Run the same source enumeration and still-image request as a scan,
    /// without retaining pixels, opening the selection overlay or decoding.
    @MainActor static func verifyDirectAccess() async throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw CaptureError.displayNotFound
        }
        let region = CGRect(x: screen.frame.minX, y: screen.frame.maxY - 64,
                            width: 64, height: 64)
        _ = try await image(of: screen, region: region)
    }

    @MainActor static func image(of screen: NSScreen, region: CGRect? = nil) async throws -> CGImage {
        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            throw CaptureError.displayNotFound
        }

        // Use the callback explicitly to work across supported macOS 14+ SDKs.
        let content: SCShareableContent = try await withCheckedThrowingContinuation { continuation in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { result, error in
                if let error { continuation.resume(throwing: error) }
                else if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: CaptureError.displayNotFound) }
            }
        }
        guard let display = content.displays.first(where: { $0.displayID == screenNumber.uint32Value }) else {
            throw CaptureError.displayNotFound
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        if let region {
            // Convert global, y-up AppKit coordinates to the display's top-left origin.
            config.sourceRect = CGRect(x: region.minX - screen.frame.minX, y: screen.frame.maxY - region.maxY,
                                       width: region.width, height: region.height)
            // Preserve fine stripes on Retina displays, just as in manual capture.
            config.width = Int((region.width * screen.backingScaleFactor).rounded())
            config.height = Int((region.height * screen.backingScaleFactor).rounded())
        } else {
            config.width = Int(screen.frame.width * screen.backingScaleFactor)
            config.height = Int(screen.frame.height * screen.backingScaleFactor)
        }
        config.capturesAudio = false
        config.showsCursor = false
        config.scalesToFit = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
