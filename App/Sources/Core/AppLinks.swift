// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// External links shown in Settings > About. Change URLs here, not in views.
///
/// The privacy policy and support pages are hosted separately (the "host
/// privacy and support pages" issue). Every URL here must return HTTP 200
/// before an App Store submission.
enum AppLinks {
    static let privacyPolicy = URL(string: "https://unkernel.jarobe.dev/privacy")!
    static let support = URL(string: "https://unkernel.jarobe.dev/support")!
    static let appSource = URL(string: "https://github.com/jarobelabs/unkernel-ios")!
    static let unkernelProject = URL(string: "https://unkernel.dev")!

    static let all: [URL] = [privacyPolicy, support, appSource, unkernelProject]
}
