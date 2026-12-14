// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// First launch: pick the distro of the first machine, before anything boots.
struct DistroChooserView: View {
    @Environment(VMController.self) private var vm
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "terminal")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text("Choose Your Linux")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Both are included in the app.")
                    .foregroundStyle(.secondary)
                ForEach(Distro.allCases) { distro in
                    option(distro)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Text("You can add a machine with the other one later from Machines.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 420)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .background(Theme.terminalBackground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("distro-chooser")
    }

    private func option(_ distro: Distro) -> some View {
        Button {
            do { try vm.machines.chooseFirstDistro(distro) }
            catch { errorMessage = "Could not create the machine. \(error.localizedDescription)" }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(distro.displayName)
                        .font(.headline)
                    Text(summary(distro))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("distro-\(distro.rawValue)")
    }

    private func summary(_ distro: Distro) -> String {
        switch distro {
        case .debian: "Install packages with apt. The usual choice."
        case .alpine: "Small and light, with apk packages."
        }
    }
}
