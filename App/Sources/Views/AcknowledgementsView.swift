import SwiftUI

/// Licenses of what the app bundles. The kernel (unkernel.wasm) is Linux plus
/// unkernel's GPL-2.0 code; its exact source is the pinned unkernel commit.
struct AcknowledgementsView: View {
    let info: BuildInfo

    var body: some View {
        List {
            Section {
                NavigationLink {
                    LicenseTextView(title: "Linux & unkernel kernel", preamble: kernelNotice, file: "unkernel-LICENSE.txt")
                } label: {
                    row("Linux kernel & unkernel kernel", "GPL-2.0 · unkernel.wasm")
                }
            } header: {
                Text("Kernel")
            } footer: {
                Text("Source code: \(info.unkernelSource)")
            }

            Section("Software") {
                NavigationLink {
                    LicenseTextView(title: "unkernel SDK", preamble: "unkernel \(info.unkernel) — the JavaScript SDK that loads and runs the kernel.\nhttps://github.com/pithings/unkernel", file: "unkernel-LICENSE-MIT.txt")
                } label: {
                    row("unkernel SDK", "MIT · \(info.unkernel)")
                }
                NavigationLink {
                    LicenseTextView(title: "xterm.js", preamble: "@xterm/xterm \(info.xterm) — the terminal emulator.\nhttps://github.com/xtermjs/xterm.js", file: "xterm-LICENSE.txt")
                } label: {
                    row("xterm.js", "MIT · \(info.xterm)")
                }
                NavigationLink {
                    LicenseTextView(title: "xterm.js fit addon", preamble: "@xterm/addon-fit \(info.xtermAddonFit)\nhttps://github.com/xtermjs/xterm.js", file: "xterm-addon-fit-LICENSE.txt")
                } label: {
                    row("xterm.js fit addon", "MIT · \(info.xtermAddonFit)")
                }
            }

            Section {
                NavigationLink {
                    LicenseTextView(title: "Third-Party Software", preamble: "The unkernel release's notices for what its kernel bundle and images carry (BusyBox, Alpine Linux and others). The bundled distribution is \(info.distroImage).", file: "unkernel-THIRD-PARTY.md")
                } label: {
                    row("Third-party software", "BusyBox, Alpine Linux and more")
                }
            } header: {
                Text("Distribution")
            } footer: {
                Text("Alpine Linux's packages keep their own licenses; their sources are at https://gitlab.alpinelinux.org/alpine/aports.")
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var kernelNotice: String {
        """
        Unkernel includes unkernel.wasm: the Linux kernel and unkernel's own kernel code, compiled to WebAssembly, \
        distributed under the GNU General Public License, version 2.

        The complete corresponding source code is the unkernel repository at commit \(info.unkernelCommit) \
        (release \(info.unkernelTag)):
        \(info.unkernelSource)
        \(info.unkernelRelease)

        This app does not modify the kernel. The full license text follows.
        """
    }

    private func row(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct LicenseTextView: View {
    let title: String
    let preamble: String
    let file: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(preamble)
                    .font(.callout)
                    .textSelection(.enabled)
                Divider()
                Text(Self.load(file))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    static func load(_ file: String) -> String {
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Licenses")
            ?? Bundle.main.url(forResource: name, withExtension: ext),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "License text missing from the app bundle: \(file)" }
        return text
    }
}
