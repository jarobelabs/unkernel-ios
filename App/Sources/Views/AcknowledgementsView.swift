// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// Licenses of what the app bundles. The app's own code is GPL-2.0-or-later;
/// the kernel (unkernel.wasm) is Linux plus unkernel's GPL-2.0 code, whose
/// exact source is the pinned unkernel commit; each distro image's packages
/// are listed with their licenses and sources (Scripts/gen-manifests.sh).
struct AcknowledgementsView: View {
    let info: BuildInfo
    private let manifests: [Distro: PackageManifest]

    init(info: BuildInfo) {
        self.info = info
        var manifests: [Distro: PackageManifest] = [:]
        for distro in Distro.allCases {
            manifests[distro] = try? PackageManifest.load(distro)
        }
        self.manifests = manifests
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    LicenseTextView(title: "Unkernel", preamble: appNotice, file: SourceOffer.appLicenseFile)
                } label: {
                    row("Unkernel app", "GPL-2.0-or-later · \(Self.appVersion)")
                }
                NavigationLink {
                    SourceOfferView(info: info)
                } label: {
                    row("Source code offer", "GPL-2.0 §3(b) · kernel, packages and app")
                }
            } header: {
                Text("Unkernel app")
            } footer: {
                Text("Source code: \(SourceOffer.appRepository)")
            }

            Section {
                NavigationLink {
                    LicenseTextView(title: "Linux & unkernel kernel", preamble: kernelNotice, file: "unkernel-LICENSE.txt")
                } label: {
                    row("Linux kernel & unkernel kernel", "GPL-2.0 · unkernel.wasm")
                }
            } header: {
                Text("Kernel")
            } footer: {
                Text("Source code: \(info.unkernelSource)\nWritten offer: for at least three years, Jarobe Labs will provide the complete corresponding source of the kernel and every GPL or LGPL package on request (\(SourceOffer.contactEmail)); see Source code offer above.")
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
                packagesRow(.debian)
                NavigationLink {
                    LicenseTextView(title: "Alpine Linux", preamble: alpineNotice, file: "unkernel-THIRD-PARTY.md")
                } label: {
                    row("Alpine Linux 3.24", info.image(of: .alpine) ?? "alpine.erofs")
                }
                packagesRow(.alpine)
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

    private var appNotice: String {
        """
        Unkernel for iPhone and iPad \(Self.appVersion), copyright © 2026 Jarobe Labs.

        The app's own code is free software under the GNU General Public License, version 2 or (at your option) \
        any later version (GPL-2.0-or-later). Its source code is at \(SourceOffer.appRepository).

        Bundled components keep their own licenses, listed in Acknowledgements. Nothing in the app's terms \
        restricts the rights the GPL gives you for the kernel or any other GPL or LGPL component. The full license text follows.
        """
    }

    @ViewBuilder
    private func packagesRow(_ distro: Distro) -> some View {
        let manifest = manifests[distro]
        NavigationLink {
            PackageListView(title: "\(distro.displayName) Packages", manifest: manifest)
        } label: {
            row(
                manifest.map { "Packages (\($0.packages.count))" } ?? "Packages",
                manifest == nil ? "Package list missing from this build" : "Name, version, license and source of each"
            )
        }
    }

    static var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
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
        /usr/share/doc/<package>/copyright. Packages lists every installed package with its license and its exact \
        source version on https://snapshot.debian.org and https://sources.debian.org.

        Debian is a registered trademark of Software in the Public Interest, Inc. This app is not affiliated with or endorsed by the Debian project.
        """
    }

    private var alpineNotice: String {
        """
        Alpine Linux 3.24 image built by the unkernel project (\(info.image(of: .alpine) ?? "alpine.erofs")), bundled unmodified from release \(info.unkernelTag).

        Alpine's packages keep their own licenses; their sources are at https://gitlab.alpinelinux.org/alpine/aports \
        (tag v3.24.4). Packages lists every installed package with its license and the aports commit it was built from. \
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
        BundledLicense.text(file) ?? "License text missing from the app bundle: \(file)"
    }
}

/// The GPL-2.0 §3(b) written offer (Licenses/SOURCE-OFFER.md), for this
/// app version and the bundled unkernel release.
struct SourceOfferView: View {
    let info: BuildInfo

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Applies to Unkernel \(AcknowledgementsView.appVersion), which bundles unkernel \(info.unkernelTag) (kernel commit \(info.unkernelCommit)).")
                    .font(.callout)
                    .textSelection(.enabled)
                if let mail = URL(string: "mailto:\(SourceOffer.contactEmail)?subject=Unkernel%20source%20code%20request") {
                    Link(destination: mail) {
                        Label("Request source: \(SourceOffer.contactEmail)", systemImage: "envelope")
                    }
                }
                Divider()
                Text(LicenseTextView.load(SourceOffer.file))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Source Code Offer")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A distro image's installed packages (PackageManifest), searchable.
struct PackageListView: View {
    let title: String
    let manifest: PackageManifest?
    @State private var query = ""

    var body: some View {
        List {
            if let manifest {
                let shown = manifest.filtered(by: query)
                Section {
                    ForEach(shown) { package in
                        NavigationLink {
                            PackageDetailView(package: package)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(package.name) \(package.version)")
                                Text(package.license).font(.caption).foregroundStyle(.secondary)
                                if package.source != package.name {
                                    Text("source: \(package.source)").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text(query.isEmpty ? "\(manifest.packages.count) packages" : "\(shown.count) of \(manifest.packages.count)")
                } footer: {
                    Text("Read from \(manifest.image ?? "the image") (SHA-256 \(manifest.sha256 ?? "?")). On Debian, each package's full terms are in /usr/share/doc/<package>/copyright inside the image. The complete source of every GPL or LGPL package is also available on request: see Source code offer.")
                }
            } else {
                Text("The package list is missing from this build.").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $query, prompt: "Name, license or source")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PackageDetailView: View {
    let package: PackageManifest.Package

    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: package.version)
                LabeledContent("Source", value: package.source)
                LabeledContent("Source Version", value: package.sourceVersion)
            }
            Section("License") {
                Text(package.license).textSelection(.enabled)
            }
            Section("Source Code") {
                ForEach(package.sourceURLs, id: \.self) { url in
                    VStack(alignment: .leading, spacing: 4) {
                        Link(url.host() ?? url.absoluteString, destination: url)
                        Text(url.absoluteString)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle(package.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
