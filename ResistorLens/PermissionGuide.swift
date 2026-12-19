import AppKit
import SwiftUI

/// macOS owns both system prompts. Only mark setup complete after a real
/// ScreenCaptureKit still succeeds, including across a required restart.
struct PermissionGuide: View {
    @ObservedObject var settings: AppSettings
    let close: () -> Void
    @State private var granted = CGPreflightScreenCaptureAccess()
    @State private var requested = false
    @State private var checked = false
    @State private var verifying = false
    @State private var failed = false
    @State private var checkTask: Task<Void, Never>?

    private func refresh() {
        granted = CGPreflightScreenCaptureAccess()
        if !granted {
            checked = false
            settings.captureVerified = false
        }
    }

    private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func verify() {
        refresh()
        guard granted, !verifying else { return }
        verifying = true
        failed = false
        checkTask = Task { @MainActor in
            defer { verifying = false }
            do {
                try await ScreenCapture.verifyDirectAccess()
                guard !Task.isCancelled else { return }
                refresh()
                checked = granted
                settings.captureVerified = granted
                failed = !granted
            } catch {
                guard !Task.isCancelled else { return }
                settings.captureVerified = false
                failed = true
                refresh()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Set up Resistor Radar").font(.title2.bold())
                    Text("Screen access lets the app read resistor colors.").foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Label("1. Screen Recording", systemImage: granted ? "checkmark.circle.fill" : "display")
                    .font(.headline)
                if granted {
                    Text("Screen Recording is enabled.")
                } else {
                    Text("Click Request Access. In System Settings → Privacy & Security → Screen & System Audio Recording, enable Resistor Radar.")
                    Text("If macOS asks you to quit and reopen, this guide will resume at step 2.")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("2. Direct screen access", systemImage: checked ? "checkmark.circle.fill" : "rectangle.dashed")
                    .font(.headline)
                if checked {
                    Text("Access verified. You can close setup and start reading resistors.")
                    Text("Read resistor  \(settings.activationShortcut.displayName)     •     Hover Detect  \(settings.hoverShortcut.displayName)")
                        .font(.callout.bold())
                } else {
                    Text("Click Verify Access. If macOS asks to bypass the system private window picker, choose Allow to enable direct readings.")
                    Text("The check takes one small test image and immediately discards it. No resistor is scanned. Resistor Radar never records audio.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if failed {
                Label("Access check failed. Confirm permission in System Settings, quit and reopen Resistor Radar, then try again.", systemImage: "exclamationmark.triangle")
                    .font(.callout.bold())
            } else if requested && !granted {
                Text("After enabling access, return here and click Check Again.").font(.callout.bold())
            }
            Spacer(minLength: 0)
            Divider()
            HStack(spacing: 10) {
                if checked {
                    Spacer()
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                } else {
                    Button("Later", action: close)
                    Spacer()
                    Button("Open System Settings…", action: openSettings)
                    if granted {
                        Button(verifying ? "Checking…" : "Verify Access", action: verify)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button(requested ? "Check Again" : "Request Access") {
                            if !requested {
                                requested = true
                                _ = CGRequestScreenCaptureAccess()
                            }
                            refresh()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .disabled(verifying)
        }
        .fixedSize(horizontal: false, vertical: false)
        .padding(24)
        .frame(width: 536, height: 462)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onDisappear { checkTask?.cancel() }
    }
}
