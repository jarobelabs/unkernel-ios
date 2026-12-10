// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI
import UIKit

extension Notification.Name {
    /// Posted by UIWindow when the device is shaken.
    static let deviceDidShake = Notification.Name("dev.jarobe.unkernel.deviceDidShake")
    /// Posted after a bug report was handed to Sentry (ContentView shows a toast).
    static let bugReportSent = Notification.Name("dev.jarobe.unkernel.bugReportSent")
}

extension UIWindow {
    // The shake reaches the window through the responder chain from whatever is
    // first responder (usually the terminal's web view). Shake-to-undo is
    // turned off in UnkernelApp.init, so iOS's "Undo Typing" alert never shows.
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .deviceDidShake, object: self)
        }
        super.motionEnded(motion, with: event)
    }
}

/// Shake → screenshot → "Report a Bug" sheet (BugReportView) → Sentry user
/// feedback. Presented with UIKit on the topmost view controller, so it opens
/// over Settings too.
@MainActor
final class RageShake {
    static let shared = RageShake()

    private var settings: AppSettings?
    private var makeContext: (() -> FeedbackContext)?
    private var observer: NSObjectProtocol?
    private weak var presented: UIViewController?
    private var lastShake = Date.distantPast

    func install(settings: AppSettings, context: @escaping () -> FeedbackContext) {
        self.settings = settings
        makeContext = context
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .deviceDidShake, object: nil, queue: .main) { note in
            let window = note.object as? UIWindow
            MainActor.assumeIsolated { RageShake.shared.shaken(in: window) }
        }
    }

    private func shaken(in window: UIWindow?) {
        // Consent off: a shake does nothing.
        guard let settings, settings.sendDiagnostics, let makeContext else { return }
        let now = Date()
        guard now.timeIntervalSince(lastShake) > 2 else { return }
        lastShake = now
        guard presented == nil,
              let window = window ?? Self.keyWindow,
              let top = Self.topViewController(from: window.rootViewController),
              !(top is UIAlertController), !top.isBeingDismissed
        else { return }

        // Before the sheet exists, so it shows what the user was looking at.
        let screenshot = Self.screenshot(of: window)
        let context = makeContext()
        // Weak: the view's closures live inside the controller (no retain cycle);
        // the presenter keeps it alive while it is on screen.
        weak var host: UIHostingController<BugReportView>?
        let view = BugReportView(screenshot: screenshot, available: Telemetry.isAvailable) { message, includeScreenshot in
            let sent = Telemetry.sendFeedback(
                message: message,
                screenshot: includeScreenshot ? screenshot?.png : nil,
                context: context
            )
            host?.dismiss(animated: true)
            if sent { NotificationCenter.default.post(name: .bugReportSent, object: nil) }
        } onCancel: {
            host?.dismiss(animated: true)
        }
        let controller = UIHostingController(rootView: view)
        controller.overrideUserInterfaceStyle = .dark
        host = controller
        presented = controller
        top.present(controller, animated: true)
    }

    // MARK: - Screenshot

    struct Screenshot {
        var image: UIImage
        var png: Data
    }

    /// The window as it is now, at most 1600 px on its longest side. PNG: the
    /// SDK labels a feedback screenshot as image/png.
    static func screenshot(of window: UIWindow) -> Screenshot? {
        let bounds = window.bounds
        let longest = max(bounds.width, bounds.height)
        guard longest > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = min(window.screen.scale, 1600 / longest)
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        guard let png = image.pngData() else { return nil }
        return Screenshot(image: image, png: png)
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    private static func topViewController(from root: UIViewController?) -> UIViewController? {
        var top = root
        while let next = top?.presentedViewController { top = next }
        return top
    }
}
