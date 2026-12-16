// SPDX-License-Identifier: GPL-2.0-or-later

import UIKit
import WebKit

/// The WKWebView that shows the terminal, plus the app's hardware-keyboard
/// shortcuts (font size, Esc on ⌘.). No private WebKit API: the keyboard
/// accessory bar is a sibling view in our own hierarchy (TerminalHostView),
/// not WebKit's inputAccessoryView.
final class TerminalWebView: WKWebView {
    /// Called for the app's hardware-keyboard shortcuts.
    var onShortcut: ((Shortcut) -> Void)?

    enum Shortcut {
        case fontBigger, fontSmaller, fontReset, escape
    }

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        isOpaque = false
        backgroundColor = Theme.terminalBackgroundUI
        scrollView.backgroundColor = Theme.terminalBackgroundUI
        // The page lays itself out to the view and scrolls its own scrollback;
        // the web view's scroll view must not move it (e.g. when the keyboard shows).
        scrollView.isScrollEnabled = false
        scrollView.bounces = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.keyboardDismissMode = .none
        allowsLinkPreview = false
        allowsBackForwardNavigationGestures = false
        accessibilityIdentifier = "terminal"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var keyCommands: [UIKeyCommand]? {
        let commands: [(String, String, Selector, Bool)] = [
            ("+", "Bigger Text", #selector(fontBigger), false),
            ("=", "Bigger Text", #selector(fontBigger), true), // + without Shift; hidden from the ⌘ overlay
            ("-", "Smaller Text", #selector(fontSmaller), false),
            ("0", "Default Text Size", #selector(fontReset), false),
            (".", "Send Escape", #selector(sendEscape), false),
        ]
        return commands.map { input, title, action, hidden in
            let cmd = UIKeyCommand(title: title, action: action, input: input, modifierFlags: .command)
            cmd.wantsPriorityOverSystemBehavior = true
            if hidden { cmd.attributes = .hidden }
            return cmd
        }
    }

    @objc private func fontBigger() { onShortcut?(.fontBigger) }
    @objc private func fontSmaller() { onShortcut?(.fontSmaller) }
    @objc private func fontReset() { onShortcut?(.fontReset) }
    @objc private func sendEscape() { onShortcut?(.escape) }
}

/// The bar shown above the software keyboard: terminal keys iOS keyboards
/// lack, plus paste and hide-keyboard. A plain view with UIControl events
/// only: no gesture recognizers (see README, "Rotation crash"). Arrow keys
/// repeat while held, driven by touchDown / touchUp* / touchCancel.
final class KeyboardAccessoryBar: UIView {
    static let height: CGFloat = 48

    var onKey: ((TerminalKey) -> Void)?
    var onPaste: (() -> Void)?
    var onHideKeyboard: (() -> Void)?

    private var controlButton: UIButton?
    private var repeatTimer: Timer?
    private var repeatingKey: TerminalKey?
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        MainActor.assumeIsolated { repeatTimer?.invalidate() }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopRepeating() }
    }

    override var isHidden: Bool {
        didSet { if isHidden { stopRepeating() } }
    }

    func setControlActive(_ active: Bool) {
        guard let button = controlButton else { return }
        var config = button.configuration
        config?.baseBackgroundColor = active ? .systemTeal : .secondarySystemFill
        config?.baseForegroundColor = active ? .black : .label
        button.configuration = config
        button.accessibilityValue = active ? "On" : "Off"
    }

    /// Stops a held arrow key; called on rotation, hide, window change and deinit.
    func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatingKey = nil
    }

    private func build() {
        accessibilityIdentifier = "keyboard-bar"
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delaysContentTouches = false
        scroll.alwaysBounceHorizontal = false
        addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        for key in TerminalKey.accessoryBar {
            let button = makeButton(title: key.title, symbol: nil, label: key.accessibilityLabel, identifier: "key-\(key.title)")
            if key.isRepeatable {
                button.addAction(UIAction { [weak self] _ in self?.startRepeating(key) }, for: .touchDown)
                for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit] {
                    button.addAction(UIAction { [weak self] _ in self?.stopRepeating() }, for: event)
                }
            } else {
                button.addAction(UIAction { [weak self] _ in self?.tap(key) }, for: .touchUpInside)
            }
            if key == .control { controlButton = button }
            stack.addArrangedSubview(button)
        }

        let paste = makeButton(title: nil, symbol: "doc.on.clipboard", label: "Paste", identifier: "key-paste")
        paste.addAction(UIAction { [weak self] _ in self?.onPaste?() }, for: .touchUpInside)
        let hide = makeButton(title: nil, symbol: "keyboard.chevron.compact.down", label: "Hide keyboard", identifier: "key-hide")
        hide.addAction(UIAction { [weak self] _ in self?.onHideKeyboard?() }, for: .touchUpInside)
        stack.addArrangedSubview(paste)
        stack.addArrangedSubview(hide)

        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        setControlActive(false)
    }

    private func makeButton(title: String?, symbol: String?, label: String, identifier: String) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemFill
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        if let title {
            var attributed = AttributedString(title)
            attributed.font = .monospacedSystemFont(ofSize: 16, weight: .medium)
            config.attributedTitle = attributed
        }
        if let symbol {
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        }
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        // Buttons never take focus from the terminal's text input.
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        return button
    }

    private func tap(_ key: TerminalKey) {
        feedback.impactOccurred(intensity: 0.5)
        onKey?(key)
    }

    /// Sends the key now, then repeats it after a short hold until a touch-up / cancel.
    private func startRepeating(_ key: TerminalKey) {
        stopRepeating()
        tap(key)
        repeatingKey = key
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.repeatingKey == key, self.window != nil, !self.isHidden else { return }
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard self.repeatingKey == key, self.window != nil, !self.isHidden else {
                            self.stopRepeating()
                            return
                        }
                        self.onKey?(key)
                    }
                }
            }
        }
    }
}
