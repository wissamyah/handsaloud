import AppKit
import ApplicationServices
import AVFoundation
import Speech

public enum Permission: String, CaseIterable, Identifiable, Sendable {
    case microphone, speech, screen, accessibility
    public var id: String { rawValue }

    public var isGranted: Bool {
        switch self {
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speech: SFSpeechRecognizer.authorizationStatus() == .authorized
        case .screen: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted()
        }
    }

    /// Shows the system question, or opens System Settings when it was already answered.
    @MainActor public func request() async {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else { openSettings() }
        case .speech:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                await withCheckedContinuation { done in
                    // The callback arrives on a background queue, so it must not inherit the main actor.
                    SFSpeechRecognizer.requestAuthorization { @Sendable _ in done.resume() }
                }
            } else { openSettings() }
        case .screen:
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }

    @MainActor private func openSettings() {
        let pane = switch self {
        case .microphone: "Privacy_Microphone"
        case .speech: "Privacy_SpeechRecognition"
        case .screen: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
