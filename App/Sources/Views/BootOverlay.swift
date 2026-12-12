// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// Boot progress, and the halted / failed states with a restart button.
struct BootOverlay: View {
    @Environment(VMController.self) private var vm
    /// Opens Settings (memory size) from the out-of-memory card.
    var openSettings: () -> Void = {}

    var body: some View {
        Group {
            switch vm.phase {
            case .starting:
                card {
                    progressBody(detail: "Loading", progress: nil)
                }
            case let .booting(detail, progress):
                card {
                    progressBody(detail: detail, progress: progress)
                }
            case let .failed(message):
                card {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.yellow)
                        Text("The machine stopped")
                            .font(.headline)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                        restartButton
                    }
                }
            case let .halted(message):
                card {
                    VStack(spacing: 14) {
                        Image(systemName: "power")
                            .font(.system(size: 34))
                            .foregroundStyle(Theme.accent)
                        Text(message)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        restartButton
                    }
                }
            case let .memoryStopped(message):
                card {
                    VStack(spacing: 14) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 34))
                            .foregroundStyle(.orange)
                        Text("Out of memory")
                            .font(.headline)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                        restartButton
                        Button {
                            openSettings()
                        } label: {
                            Label("Open Settings", systemImage: "gearshape")
                                .frame(minWidth: 160)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                    .accessibilityIdentifier("memory-card")
                }
            case .running, .unsupported:
                EmptyView()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: vm.phase)
    }

    private var restartButton: some View {
        Button {
            vm.reboot()
        } label: {
            Label("Start Again", systemImage: "arrow.clockwise")
                .frame(minWidth: 160)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private func progressBody(detail: String, progress: Double?) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Theme.accent)
            Text(vm.bootDistro.map { "Booting \($0.displayName)" } ?? "Booting Linux")
                .font(.headline)
            if let progress {
                ProgressView(value: progress)
                    .frame(width: 200)
            } else {
                ProgressView()
            }
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
        }
        .accessibilityElement(children: .combine)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(24)
            .frame(maxWidth: 340)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
    }
}
