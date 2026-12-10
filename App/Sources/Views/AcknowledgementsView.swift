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
                    LicenseTextView(title: "xterm.js serialize addon", preamble: "@xterm/addon-serialize \(info.xtermAddonSerialize ?? "") — keeps the terminal's contents across a restart.\nhttps://github.com/xtermjs/xterm.js", file: "xterm-addon-serialize-LICENSE.txt")
                } label: {
                    row("xterm.js serialize addon", "MIT · \(info.xtermAddonSerialize ?? "")")
                }
                NavigationLink {
                    LicenseTextView(title: "xterm.js web links addon", preamble: "@xterm/addon-web-links \(info.xtermAddonWebLinks ?? "") — makes links in the terminal tappable.\nhttps://github.com/xtermjs/xterm.js", file: "xterm-addon-web-links-LICENSE.txt")
                } label: {
                    row("xterm.js web links addon", "MIT · \(info.xtermAddonWebLinks ?? "")")
                }
                NavigationLink {
                    LicenseTextView(title: "xterm.js fit addon", preamble: "@xterm/addon-fit \(info.xtermAddonFit)\nhttps://github.com/xtermjs/xterm.js", file: "xterm-addon-fit-LICENSE.txt")
                } label: {
                    row("xterm.js fit addon", "MIT · \(info.xtermAddonFit)")
                }
            }

            Section {
                NavigationLink {
                    LicenseTextView(title: "Debian", preamble: debianNotice, file: "unkernel-THIRD-PARTY.md")
                } label: {
                    row("Debian 13 \"trixie\"", info.image(of: .debian) ?? "debian.erofs")
                }
                NavigationLink {
                    LicenseTextView(title: "Alpine Linux", preamble: alpineNotice, file: "unkernel-THIRD-PARTY.md")
                } label: {
                    row("Alpine Linux 3.24", info.image(of: .alpine) ?? "alpine.erofs")
                }
                NavigationLink {
                    LicenseTextView(title: "Third-Party Software", preamble: "The unkernel release's notices for what its kernel bundle and distro images carry (BusyBox, Debian, Alpine Linux and others).", file: "unkernel-THIRD-PARTY.md")
                } label: {
                    row("Third-party software", "unkernel release THIRD-PARTY.md")
                }
            } header: {
                Text("Distributions")
            } footer: {
                Text("Both images are bundled unmodified from the unkernel release \(info.unkernelTag). With the network on, packages you install are downloaded by the guest from the distributions' own mirrors and run only inside the virtual machine; each keeps its own license.")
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

    private var debianNotice: String {
        """
        The default distribution is a Debian 13 ("trixie") image built by the unkernel project (\(info.image(of: .debian) ?? "debian.erofs")), \
        bundled unmodified from release \(info.unkernelTag).

        Debian is made of many packages, each under its own license; inside the image, each package's terms are in \
        /usr/share/doc/<package>/copyright. Sources: https://sources.debian.org and https://www.debian.org/distrib/packages.

        Debian is a registered trademark of Software in the Public Interest, Inc. This app is not affiliated with or endorsed by the Debian project.
        """
    }

    private var alpineNotice: String {
        """
        Alpine Linux 3.24 image built by the unkernel project (\(info.image(of: .alpine) ?? "alpine.erofs")), bundled unmodified from release \(info.unkernelTag).

        Alpine's packages keep their own licenses; their sources are at https://gitlab.alpinelinux.org/alpine/aports. \
        BusyBox (GPL-2.0) is part of the base system.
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
