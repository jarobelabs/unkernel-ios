// SPDX-License-Identifier: GPL-2.0-or-later

import UIKit

/// Lays out the terminal web view and the keyboard accessory bar in the app's
/// own window:
///
///   web view (safe area top/sides)  ─ bottom pinned to ─▶ bar top
///   bar (safe area sides)           ─ bottom pinned to ─▶ keyboardLayoutGuide.top
///
/// The bar has height 0 and is hidden unless a software keyboard is up, so the
/// terminal always ends just above the keyboard (or the screen's safe area).
/// Nothing here lives in the keyboard's window, nothing swaps classes, and no
/// gesture recognizers are added: rotation re-lays out plain constraints.
final class TerminalHostView: UIView {
    private var webView: TerminalWebView?
    let bar = KeyboardAccessoryBar()

    /// Called once a size change (rotation, keyboard, split view) has settled.
    var onSettledResize: (() -> Void)?
    /// DEBUG / UI tests: keep the bar visible even without a software keyboard.
    var forceBarVisible = false {
        didSet { updateBar(animated: false) }
    }

    private var barHeight: NSLayoutConstraint!
    private var keyboardOverlap: CGFloat = 0
    private var lastSettledSize: CGSize = .zero
    private var settleWork: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        backgroundColor = Theme.terminalBackgroundUI

        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)

        keyboardLayoutGuide.usesBottomSafeArea = true
        keyboardLayoutGuide.followsUndockedKeyboard = true
        barHeight = bar.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            barHeight,
        ])
        bar.isHidden = true

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    func setWebView(_ webView: TerminalWebView?) {
        self.webView?.removeFromSuperview()
        self.webView = webView
        lastSettledSize = .zero
        settleWork?.cancel()
        guard let webView else { return }
        webView.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(webView, belowSubview: bar)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            webView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: bar.topAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated {
            settleWork?.cancel()
            NotificationCenter.default.removeObserver(self)
        }
    }

    // MARK: - Keyboard

    @objc private func keyboardFrameChanged(_ note: Notification) {
        let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        let bounds = window.map { convert(self.bounds, to: $0.screen.coordinateSpace) } ?? .null
        keyboardOverlap = TerminalGeometry.keyboardOverlap(keyboardFrame: frame, bounds: bounds)
        updateBar(animated: true)
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        keyboardOverlap = 0
        updateBar(animated: true)
    }

    private func updateBar(animated: Bool) {
        let visible = TerminalGeometry.accessoryBarVisible(keyboardOverlap: keyboardOverlap, forced: forceBarVisible)
        let height = visible ? KeyboardAccessoryBar.height : 0
        guard barHeight.constant != height || bar.isHidden == visible else { return }
        barHeight.constant = height
        bar.isHidden = !visible
        if animated, window != nil {
            UIView.animate(withDuration: 0.2) { self.layoutIfNeeded() }
        }
    }

    // MARK: - Size changes

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = webView?.bounds.size else { return }
        guard TerminalGeometry.isUsable(size), size != lastSettledSize else { return }
        // A held arrow key must not keep firing across a rotation.
        bar.stopRepeating()
        // The edit menu points at a spot that moves with the layout.
        webView?.dismissEditMenu()
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard let now = self.webView?.bounds.size else { return }
            guard TerminalGeometry.isUsable(now) else { return }
            self.lastSettledSize = now
            self.onSettledResize?()
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}
