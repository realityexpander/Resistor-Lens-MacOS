import AppKit

@main
struct ResistorLensApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        // NSApplication holds a weak delegate. Keep it alive for the entire run loop.
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
