// SPDX-License-Identifier: GPL-2.0-or-later

import UIKit

/// Lays out the terminal web view and the keyboard accessory bar in the app's
/// own window:
///
///   web view (safe area top/sides)  ─ bottom pinned to ─▶ bar top
///   bar                             ─ bottom pinned to ─▶ keyboard boundary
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
    private var guideBottom: NSLayoutConstraint!
    private var frameBottom: NSLayoutConstraint!
    private var keyboardScreenFrame: CGRect?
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
        guideBottom = bar.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)
        frameBottom = bar.bottomAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            guideBottom,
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
        if let screen = note.object as? UIScreen, let window, screen !== window.screen { return }
        keyboardScreenFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        updateBar(animated: true)
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        if let screen = note.object as? UIScreen, let window, screen !== window.screen { return }
        keyboardScreenFrame = nil
        updateBar(animated: true)
    }

    private func updateBar(animated: Bool) {
        let keyboardFrame = keyboardScreenFrame.flatMap { frame in
            window.map { convert(frame, from: $0.screen.coordinateSpace) }
        }
        let overlap = TerminalGeometry.keyboardOverlap(keyboardFrame: keyboardFrame, bounds: bounds)
        let visible = TerminalGeometry.accessoryBarVisible(keyboardOverlap: overlap, forced: forceBarVisible)
        var height = visible ? KeyboardAccessoryBar.height : 0
        var boundary: CGFloat?

        if traitCollection.userInterfaceIdiom == .phone, bounds.width > bounds.height {
            let safeArea = bounds.inset(by: safeAreaInsets)
            let guideTop = keyboardLayoutGuide.layoutFrame.minY
            let terminalHeight = TerminalGeometry.preferredLandscapeTerminalHeight
            if let keyboardFrame, overlap >= TerminalGeometry.softwareKeyboardMinHeight,
               keyboardFrame.minY > safeArea.minY {
                // During rotation the guide can end up near the top of the host.
                // Use the keyboard intersection once its end frame is in place.
                boundary = min(safeArea.maxY, bounds.intersection(keyboardFrame).minY)
            } else if guideTop < safeArea.minY + terminalHeight {
                // Until the guide or end frame settles, keep the terminal
                // usable with a boundary inside the host's safe area.
                boundary = min(safeArea.maxY, safeArea.minY + terminalHeight + height)
            }
            if visible {
                height = TerminalGeometry.landscapeBarHeight(
                    availableHeight: (boundary ?? guideTop) - safeArea.minY,
                    preferredHeight: KeyboardAccessoryBar.height,
                    compactHeight: KeyboardAccessoryBar.keyHeight
                )
            }
        }

        let bottomConstant = boundary.map { $0 - bounds.minY }
        let hidden = height == 0
        guard barHeight.constant != height || bar.isHidden != hidden
            || frameBottom.isActive != (bottomConstant != nil)
            || (bottomConstant.map { $0 != frameBottom.constant } ?? false) else { return }
        if let bottomConstant {
            guideBottom.isActive = false
            frameBottom.constant = bottomConstant
            frameBottom.isActive = true
        } else {
            frameBottom.isActive = false
            guideBottom.isActive = true
        }
        barHeight.constant = height
        bar.isHidden = hidden
        if animated, window != nil {
            UIView.animate(withDuration: 0.2) { self.layoutIfNeeded() }
        }
    }

    // MARK: - Size changes

    override func layoutSubviews() {
        super.layoutSubviews()
        updateBar(animated: false)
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
