// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// Defensive fallback, shown instead of the terminal if this WebKit cannot run
/// unkernel: it needs WebAssembly JSPI (WebAssembly.Suspending). The
/// deployment target is iOS / iPadOS 27, whose WebKit ships JSPI, so this
/// should never appear on a supported OS.
struct UnsupportedView: View {
    let problems: [String]
    @Binding var showSettings: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "cpu")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 40)
                    .accessibilityHidden(true)
                Text("This device's WebKit can't run Unkernel")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("Unkernel runs a real Linux kernel compiled to WebAssembly. It needs WebAssembly JavaScript Promise Integration (JSPI), which this device's WebKit doesn't report.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("This is unexpected on \(UIDevice.current.systemName) \(UIDevice.current.systemVersion). Make sure you have the latest update, restart Unkernel, and check Diagnostics below for details.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if !problems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What's missing")
                            .font(.subheadline.weight(.semibold))
                        ForEach(problems, id: \.self) { problem in
                            Label {
                                Text(problem).font(.callout.monospaced())
                            } icon: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    showSettings = true
                } label: {
                    Label("Diagnostics & Acknowledgements", systemImage: "info.circle")
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }
}
