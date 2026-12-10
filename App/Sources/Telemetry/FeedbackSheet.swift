import SwiftUI
import UIKit

extension Notification.Name {
    /// Posted by the window on a shake; `object` is the UIWindow.
    static let deviceDidShake = Notification.Name("dev.jarobe.unkernel.deviceDidShake")
}

extension UIWindow {
    /// A shake only announces itself; the sheet decides what to show and nothing is sent here.
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake {
            NotificationCenter.default.post(name: .deviceDidShake, object: self)
        }
    }
}

/// What the shake captured: a screenshot held in memory only, never written to disk.
struct FeedbackDraft: Identifiable {
    let id = UUID()
    var screenshot: UIImage?

    static func capture(_ window: UIWindow?) -> FeedbackDraft {
        guard let window, window.bounds.width > 0 else { return FeedbackDraft(screenshot: nil) }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        return FeedbackDraft(screenshot: image)
    }
}

/// Shake-to-send feedback. Nothing is captured by Sentry until the user taps Send; Cancel
/// discards the message and the screenshot.
struct FeedbackSheet: View {
    @State var draft: FeedbackDraft
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What happened?", text: $message, axis: .vertical)
                        .lineLimit(4...10)
                        .accessibilityIdentifier("feedback-message")
                } header: {
                    Text("Message")
                }

                Section {
                    if let screenshot = draft.screenshot {
                        HStack(alignment: .top, spacing: 12) {
                            Image(uiImage: screenshot)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 180)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .accessibilityLabel("Screenshot")
                            Button("Remove", role: .destructive) { draft.screenshot = nil }
                                .accessibilityIdentifier("feedback-remove-screenshot")
                        }
                    } else {
                        Text("No screenshot attached.").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Screenshot")
                } footer: {
                    Text("Screenshots can include terminal text. Remove the screenshot if it shows anything private. Feedback is anonymous and is not linked to you; nothing is sent until you tap Send.")
                }
            }
            .navigationTitle("Send Feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        Telemetry.sendFeedback(
                            message: trimmed,
                            screenshot: draft.screenshot?.jpegData(compressionQuality: 0.7)
                        )
                        dismiss()
                    }
                    .disabled(trimmed.isEmpty)
                    .accessibilityIdentifier("feedback-send")
                }
            }
        }
    }

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
}
