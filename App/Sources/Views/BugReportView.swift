// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// The "Report a Bug" sheet a shake opens (RageShake). Sends a Sentry user
/// feedback with the description, the app/machine facts in FeedbackContext,
/// and the screenshot if Include Screenshot is on.
struct BugReportView: View {
    let screenshot: RageShake.Screenshot?
    /// False when this build has no Sentry DSN: the sheet says so and cannot send.
    let available: Bool
    let onSend: (_ message: String, _ includeScreenshot: Bool) -> Void
    let onCancel: () -> Void

    @State private var message = ""
    @State private var includeScreenshot = true
    @FocusState private var focused: Bool

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                if !available {
                    Section {
                        Text("Bug reporting isn't available in this build.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    TextField("What went wrong?", text: $message, axis: .vertical)
                        .lineLimit(4...10)
                        .focused($focused)
                        .accessibilityIdentifier("bug-report-message")
                } header: {
                    Text("Description")
                }
                if let screenshot {
                    Section {
                        Toggle("Include Screenshot", isOn: $includeScreenshot)
                            .accessibilityIdentifier("bug-report-include-screenshot")
                        Image(uiImage: screenshot.image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 220)
                            .frame(maxWidth: .infinity)
                            .opacity(includeScreenshot ? 1 : 0.3)
                            .accessibilityLabel("Screenshot")
                    } header: {
                        Text("Screenshot")
                    } footer: {
                        Text("The screenshot can show what's in the terminal. Turn it off if the screen shows anything private.")
                    }
                }
                Section {
                } footer: {
                    Text("Sent with your description: the app version and build, the distribution, the memory setting, the device model and the iOS version. No name, email or terminal text is sent, except what the screenshot shows.")
                }
            }
            .navigationTitle("Report a Bug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { onSend(trimmed, includeScreenshot && screenshot != nil) }
                        .disabled(!available || trimmed.isEmpty)
                        .accessibilityIdentifier("bug-report-send")
                }
            }
            .onAppear { focused = available }
        }
    }
}
