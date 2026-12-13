// SPDX-License-Identifier: GPL-2.0-or-later

import UIKit
import WebKit

/// The WKWebView that shows the terminal, plus the app's hardware-keyboard
/// shortcuts (font size, Esc on ⌘., copy, select all) and the edit menu shown
/// after a touch selection. No private WebKit API: the keyboard accessory bar
/// is a sibling view in our own hierarchy (TerminalHostView), not WebKit's
/// inputAccessoryView.
///
/// No gesture recognizers (README, "Rotation crash"): the page detects long
/// presses itself and asks for the menu; the UIEditMenuInteraction is only
/// attached while a menu is up, and only presents it.
final class TerminalWebView: WKWebView {
    /// Called for the app's hardware-keyboard shortcuts.
    var onShortcut: ((Shortcut) -> Void)?
    var onCopy: (() -> Void)?
    /// Text from a system paste (edit menu Paste, or the keyboard bar's paste control).
    var onPasteText: ((String) -> Void)?
    var onSelectAll: (() -> Void)?
    /// Whether the terminal has a selection (the page reports changes).
    var hasSelection = false

    /// The keyboard bar's UIPasteControl target. A plain responder rather than
    /// this view: a view with a pasteConfiguration also accepts drops.
    let pasteReceiver = PasteReceiver()

    enum Shortcut {
        case fontBigger, fontSmaller, fontReset, escape
    }

    private var editMenu: UIEditMenuInteraction?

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
        pasteReceiver.onPaste = { [weak self] text in self?.onPasteText?(text) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// ⌘V is not here: WebKit performs that paste itself (no "Allow Paste"
    /// alert) and the page routes its paste event to window.UK.paste, so it
    /// takes the same path as every other paste and lands exactly once.
    override var keyCommands: [UIKeyCommand]? {
        let commands: [(String, String, Selector, Bool)] = [
            ("+", "Bigger Text", #selector(fontBigger), false),
            ("=", "Bigger Text", #selector(fontBigger), true), // + without Shift; hidden from the ⌘ overlay
            ("-", "Smaller Text", #selector(fontSmaller), false),
            ("0", "Default Text Size", #selector(fontReset), false),
            (".", "Send Escape", #selector(sendEscape), false),
            // xterm's selection is not a DOM selection, so WebKit's own ⌘C / ⌘A cannot see it.
            ("c", "Copy Selection", #selector(copyShortcut), false),
            ("a", "Select All", #selector(selectAllShortcut), false),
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
    /// ⌘C copies the selection; with none it does nothing (it never sends ^C).
    @objc private func copyShortcut() { if hasSelection { onCopy?() } }
    @objc private func selectAllShortcut() { onSelectAll?() }

    // MARK: - Edit menu

    /// Shows Copy / Paste / Select All at a point in this view (the page's CSS px).
    func presentEditMenu(at point: CGPoint) {
        guard window != nil, bounds.contains(point) else { return }
        let interaction = editMenu ?? {
            let made = UIEditMenuInteraction(delegate: self)
            addInteraction(made)
            editMenu = made
            return made
        }()
        interaction.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    func dismissEditMenu() {
        editMenu?.dismissMenu()
        detachEditMenu()
    }

    private func detachEditMenu() {
        guard let interaction = editMenu else { return }
        removeInteraction(interaction)
        editMenu = nil
    }

    // The standard edit actions, for the edit menu's Paste (a system paste: no
    // "Allow Paste" alert) and for anything else in the responder chain.
    override func copy(_ sender: Any?) {
        if hasSelection { onCopy?() }
    }

    override func paste(_ sender: Any?) {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        onPasteText?(text)
    }

    override func selectAll(_ sender: Any?) {
        onSelectAll?()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)): hasSelection
        // hasStrings does not trigger the paste alert.
        case #selector(paste(_:)): UIPasteboard.general.hasStrings
        case #selector(selectAll(_:)): true
        default: super.canPerformAction(action, withSender: sender)
        }
    }
}

extension TerminalWebView: UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        var items: [UIMenuElement] = []
        if hasSelection {
            items.append(UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.onCopy?() })
        }
        if UIPasteboard.general.hasStrings {
            // A system paste command rather than a UIAction: reading the pasteboard
            // from it does not show the "Allow Paste" alert. It reaches WebKit's
            // paste (-> the page's paste event) or our paste(_:); both end in UK.paste.
            items.append(UICommand(title: "Paste", image: UIImage(systemName: "doc.on.clipboard"), action: #selector(UIResponderStandardEditActions.paste(_:))))
        }
        items.append(UIAction(title: "Select All", image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in self?.onSelectAll?() })
        return UIMenu(children: items)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration, animator: any UIEditMenuInteractionAnimating) {
        animator.addCompletion { [weak self] in self?.detachEditMenu() }
    }
}

/// Receives pastes from the keyboard bar's UIPasteControl. The control is a
/// system paste button, so its paste never shows the "Allow Paste" alert.
final class PasteReceiver: UIResponder {
    var onPaste: ((String) -> Void)?

    override init() {
        super.init()
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            guard let text = object as? String, !text.isEmpty else { return }
            Task { @MainActor in self?.onPaste?(text) }
        }
    }
}

/// The bar shown above the software keyboard: terminal keys iOS keyboards
/// lack, plus select, copy, paste and hide-keyboard. A plain view with
/// UIControl events only: no gesture recognizers (see README, "Rotation
/// crash"). Arrow keys repeat while held, driven by touchDown / touchUp* /
/// touchCancel.
final class KeyboardAccessoryBar: UIView {
    static let height: CGFloat = 48
    static let keyHeight: CGFloat = 36

    var onKey: ((TerminalKey) -> Void)?
    var onSelectToggle: (() -> Void)?
    var onCopy: (() -> Void)?
    var onHideKeyboard: (() -> Void)?
    /// Where the paste control delivers (TerminalWebView.pasteReceiver).
    var pasteTarget: (any UIPasteConfigurationSupporting)? {
        get { pasteControl?.target }
        set { pasteControl?.target = newValue }
    }

    private var controlButton: UIButton?
    private var selectButton: UIButton?
    private var copyButton: UIButton?
    private var pasteControl: UIPasteControl?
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
        setHighlighted(controlButton, active)
    }

    func setSelectActive(_ active: Bool) {
        setHighlighted(selectButton, active)
    }

    func setCopyEnabled(_ enabled: Bool) {
        copyButton?.isEnabled = enabled
    }

    private func setHighlighted(_ button: UIButton?, _ active: Bool) {
        guard let button else { return }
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

        let select = makeButton(title: nil, symbol: "selection.pin.in.out", label: "Select text", identifier: "key-select")
        select.addAction(UIAction { [weak self] _ in self?.onSelectToggle?() }, for: .touchUpInside)
        selectButton = select
        let copy = makeButton(title: nil, symbol: "doc.on.doc", label: "Copy", identifier: "key-copy")
        copy.addAction(UIAction { [weak self] _ in self?.onCopy?() }, for: .touchUpInside)
        copy.isEnabled = false
        copyButton = copy
        let paste = makePasteControl()
        pasteControl = paste
        let hide = makeButton(title: nil, symbol: "keyboard.chevron.compact.down", label: "Hide keyboard", identifier: "key-hide")
        hide.addAction(UIAction { [weak self] _ in self?.onHideKeyboard?() }, for: .touchUpInside)
        for view in [select, copy, paste, hide] { stack.addArrangedSubview(view) }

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
        setSelectActive(false)
    }

    /// The system paste button: pasting with it never shows the "Allow Paste"
    /// alert. It is enabled while the pasteboard has text.
    private func makePasteControl() -> UIPasteControl {
        let config = UIPasteControl.Configuration()
        config.displayMode = .iconOnly
        config.cornerStyle = .medium
        config.baseBackgroundColor = .secondarySystemFill
        config.baseForegroundColor = .label
        let control = UIPasteControl(configuration: config)
        control.accessibilityIdentifier = "key-paste"
        control.translatesAutoresizingMaskIntoConstraints = false
        control.heightAnchor.constraint(equalToConstant: Self.keyHeight).isActive = true
        control.widthAnchor.constraint(equalToConstant: 44).isActive = true
        return control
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
        button.heightAnchor.constraint(equalToConstant: Self.keyHeight).isActive = true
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
