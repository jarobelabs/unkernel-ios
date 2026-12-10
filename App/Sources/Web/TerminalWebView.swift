import ObjectiveC
import UIKit
import WebKit

/// The WKWebView that shows the terminal. Two things beyond a plain web view:
///
/// - The software keyboard's accessory bar is ours (Esc, Tab, Ctrl, arrows,
///   symbols), not WebKit's form bar (‹ › Done). WebKit asks its private
///   content view, the first responder, for `inputAccessoryView`, so the
///   content view's class is swapped at runtime for a subclass that answers
///   with `accessoryBar`.
/// - Hardware-keyboard shortcuts for the app (font size, Esc on ⌘.).
final class TerminalWebView: WKWebView {
    let accessoryBar = KeyboardAccessoryBar()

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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        installAccessoryBar()
    }

    // MARK: - Keyboard accessory

    /// Swaps WebKit's content view for a runtime subclass whose
    /// `inputAccessoryView` is `accessoryBar`. Idempotent.
    func installAccessoryBar() {
        guard let content = scrollView.subviews.first(where: { NSStringFromClass(type(of: $0)).hasPrefix("WKContent") }),
              let base: AnyClass = object_getClass(content)
        else { return }
        let baseName = NSStringFromClass(base)
        if baseName.hasSuffix(Self.subclassSuffix) { return }
        guard let subclass = Self.accessorySubclass(of: base, named: baseName + Self.subclassSuffix) else { return }
        object_setClass(content, subclass)
        content.reloadInputViews()
    }

    private static let subclassSuffix = "_UnkernelAccessory"

    private static func accessorySubclass(of base: AnyClass, named name: String) -> AnyClass? {
        if let existing = NSClassFromString(name) { return existing }
        guard let subclass = objc_allocateClassPair(base, name, 0) else { return nil }
        let selector = #selector(getter: UIResponder.inputAccessoryView)
        guard let method = class_getInstanceMethod(UIResponder.self, selector) else { return nil }
        let block: @convention(block) (UIView) -> UIView? = { view in
            var node: UIView? = view.superview
            while let current = node {
                if let web = current as? TerminalWebView { return web.accessoryBar }
                node = current.superview
            }
            return nil
        }
        class_addMethod(subclass, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
        objc_registerClassPair(subclass)
        return subclass
    }

    // MARK: - Hardware keyboard

    override var keyCommands: [UIKeyCommand]? {
        let commands: [(String, UIKeyModifierFlags, String, Selector)] = [
            ("+", .command, "Bigger Text", #selector(fontBigger)),
            ("=", .command, "Bigger Text", #selector(fontBigger)),
            ("-", .command, "Smaller Text", #selector(fontSmaller)),
            ("0", .command, "Default Text Size", #selector(fontReset)),
            (".", .command, "Send Escape", #selector(sendEscape)),
        ]
        let result = commands.map { input, flags, title, action in
            let cmd = UIKeyCommand(title: title, action: action, input: input, modifierFlags: flags)
            cmd.wantsPriorityOverSystemBehavior = true
            return cmd
        }
        // Duplicate ⌘= is for keyboards where + needs Shift; hide it from the ⌘ overlay.
        result[1].attributes = .hidden
        return result
    }

    @objc private func fontBigger() { onShortcut?(.fontBigger) }
    @objc private func fontSmaller() { onShortcut?(.fontSmaller) }
    @objc private func fontReset() { onShortcut?(.fontReset) }
    @objc private func sendEscape() { onShortcut?(.escape) }
}

/// The bar above the software keyboard: terminal keys that iOS keyboards lack,
/// plus paste and hide-keyboard.
final class KeyboardAccessoryBar: UIInputView, UIInputViewAudioFeedback {
    var onKey: ((TerminalKey) -> Void)?
    var onPaste: (() -> Void)?
    var onHideKeyboard: (() -> Void)?

    private var controlButton: UIButton?
    private var repeatTimer: Timer?

    var enableInputClicksWhenVisible: Bool { true }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 48) }

    func setControlActive(_ active: Bool) {
        guard let button = controlButton else { return }
        var config = button.configuration
        config?.baseBackgroundColor = active ? .systemTeal : .secondarySystemFill
        config?.baseForegroundColor = active ? .black : .label
        button.configuration = config
        button.accessibilityValue = active ? "On" : "Off"
    }

    private func build() {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.delaysContentTouches = false
        addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        for key in TerminalKey.accessoryBar {
            let button = makeButton(title: key.title, symbol: nil, label: key.accessibilityLabel)
            button.addAction(UIAction { [weak self] _ in self?.tap(key) }, for: .touchUpInside)
            if key.isRepeatable {
                let press = UILongPressGestureRecognizer(target: self, action: #selector(repeatPress(_:)))
                press.minimumPressDuration = 0.35
                button.addGestureRecognizer(press)
                button.tag = TerminalKey.accessoryBar.firstIndex(of: key) ?? 0
            }
            if key == .control {
                controlButton = button
                button.accessibilityTraits.insert(.button)
            }
            stack.addArrangedSubview(button)
        }

        let paste = makeButton(title: nil, symbol: "doc.on.clipboard", label: "Paste")
        paste.addAction(UIAction { [weak self] _ in self?.onPaste?() }, for: .touchUpInside)
        let hide = makeButton(title: nil, symbol: "keyboard.chevron.compact.down", label: "Hide keyboard")
        hide.addAction(UIAction { [weak self] _ in self?.onHideKeyboard?() }, for: .touchUpInside)
        stack.addArrangedSubview(paste)
        stack.addArrangedSubview(hide)

        NSLayoutConstraint.activate([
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

    private func makeButton(title: String?, symbol: String?, label: String) -> UIButton {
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
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        return button
    }

    private func tap(_ key: TerminalKey) {
        UIDevice.current.playInputClick()
        onKey?(key)
    }

    @objc private func repeatPress(_ gesture: UILongPressGestureRecognizer) {
        let index = gesture.view?.tag ?? 0
        guard TerminalKey.accessoryBar.indices.contains(index) else { return }
        let key = TerminalKey.accessoryBar[index]
        switch gesture.state {
        case .began:
            onKey?(key)
            repeatTimer?.invalidate()
            repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.onKey?(key) }
            }
        case .ended, .cancelled, .failed:
            repeatTimer?.invalidate()
            repeatTimer = nil
        default:
            break
        }
    }
}
