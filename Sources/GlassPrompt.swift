// GlassPrompt: reusable non-blocking Chukki glass text-input modal replacing legacy NSAlert.runModal() prompts.
// Uses existing glass tokens, configureCenteredInput, Press capsules, and openModal(.prompt, ...).
import AppKit
import Carbon.HIToolbox

final class GlassPromptView: NSView, NSTextFieldDelegate {
    static let panelSize = NSSize(width: 340, height: 186)

    let field = NSTextField()
    let errorLabel: NSTextField
    let cancelButton: Press
    let confirmButton: Press
    private let panelView: NSView
    private let contentView: NSView
    private let fieldBox = NSView()
    private let validate: ((String) -> String?)?
    private let onConfirm: (String) -> Void
    private let onCancel: () -> Void

    init(
        title: String,
        subtitle: String,
        initialText: String,
        placeholder: String,
        confirmTitle: String,
        cancelTitle: String,
        ink: NSColor,
        light: Bool,
        accentFill: CGColor,
        onAccent: CGColor,
        validate: ((String) -> String?)?,
        onConfirm: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.validate = validate
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        let size = Self.panelSize
        let (p, c) = glass(size, radius: Tokens.Radius.sheet)
        self.panelView = p
        self.contentView = c
        errorLabel = textLabel("", Tokens.caption, Tokens.danger(light: light))
        var cancelRef: (() -> Void)?
        var confirmRef: (() -> Void)?
        cancelButton = Press(title: cancelTitle) { cancelRef?() }
        confirmButton = Press(title: confirmTitle) { confirmRef?() }
        super.init(frame: NSRect(origin: .zero, size: size))
        cancelRef = { [weak self] in self?.onCancel() }
        confirmRef = { [weak self] in self?.submit() }

        wantsLayer = true
        addSubview(panelView)

        let titleLabel = textLabel(title, Tokens.sheetTitle, ink.withAlphaComponent(Tokens.inkPrimary))
        titleLabel.frame = NSRect(x: 20, y: size.height - 42, width: size.width - 40, height: 22)
        contentView.addSubview(titleLabel)

        let subLabel = textLabel(subtitle, Tokens.body, ink.withAlphaComponent(Tokens.inkSecondary))
        subLabel.frame = NSRect(x: 20, y: size.height - 64, width: size.width - 40, height: 18)
        contentView.addSubview(subLabel)

        fieldBox.frame = NSRect(x: 20, y: 74, width: size.width - 40, height: 34)
        fieldBox.wantsLayer = true
        fieldBox.layer!.cornerRadius = Tokens.Radius.button
        fieldBox.layer!.cornerCurve = .continuous
        fieldBox.layer!.backgroundColor = ink.withAlphaComponent(highContrast ? 0.16 : 0.08).cgColor
        fieldBox.layer!.borderWidth = highContrast ? 1 : Tokens.hairline
        fieldBox.layer!.borderColor = ink.withAlphaComponent(highContrast ? 0.50 : 0.18).cgColor
        contentView.addSubview(fieldBox)

        field.frame = NSRect(x: 10, y: 4, width: fieldBox.bounds.width - 20, height: 26)
        configureCenteredInput(
            field,
            font: Tokens.font(Tokens.body),
            textColor: ink.withAlphaComponent(Tokens.inkPrimary),
            placeholder: placeholder,
            placeholderColor: ink.withAlphaComponent(Tokens.inkTertiary))
        field.stringValue = initialText
        field.delegate = self
        field.setAccessibilityLabel(title)
        fieldBox.addSubview(field)

        errorLabel.frame = NSRect(x: 20, y: 52, width: size.width - 40, height: 16)
        errorLabel.isHidden = true
        errorLabel.setAccessibilityRole(.staticText)
        contentView.addSubview(errorLabel)

        let cancelW = max(72, cancelButton.fittingSize.width.rounded(.up) + 24)
        let confirmW = max(84, confirmButton.fittingSize.width.rounded(.up) + 24)
        confirmButton.frame = NSRect(x: size.width - 20 - confirmW, y: 16, width: confirmW, height: 28)
        confirmButton.isBordered = false
        confirmButton.font = Tokens.font((Tokens.pill.size, .semibold, 0))
        confirmButton.contentTintColor = NSColor(cgColor: onAccent)
        confirmButton.ground = NSColor(cgColor: accentFill)
        confirmButton.hoverInk = ink
        confirmButton.press = true
        confirmButton.wantsLayer = true
        contentView.addSubview(confirmButton)

        cancelButton.frame = NSRect(
            x: confirmButton.frame.minX - 8 - cancelW, y: 16, width: cancelW, height: 28)
        cancelButton.isBordered = false
        cancelButton.font = Tokens.font(Tokens.pill)
        cancelButton.contentTintColor = ink.withAlphaComponent(Tokens.inkPrimary)
        cancelButton.ground = ink.withAlphaComponent(highContrast ? 0.22 : 0.10)
        cancelButton.hoverInk = ink
        cancelButton.press = true
        cancelButton.wantsLayer = true
        contentView.addSubview(cancelButton)

        setAccessibilityElement(false)
        setAccessibilityRole(.sheet)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    func focusField() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    @discardableResult
    func submit() -> Bool {
        let value = field.stringValue
        if let err = validate?(value), !err.isEmpty {
            showError(err)
            return false
        }
        errorLabel.isHidden = true
        onConfirm(value)
        return true
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        NSAccessibility.post(
            element: errorLabel, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        guard !calm, let l = fieldBox.layer else { return }
        let shake = CAKeyframeAnimation(keyPath: "position.x")
        shake.isAdditive = true
        shake.values = [0, -6, 6, -4, 4, 0]
        shake.duration = Tokens.time(0.28)
        shake.timingFunction = easeOut
        l.add(shake, forKey: "shake")
    }

    func controlTextDidChange(_ obj: Notification) {
        if !errorLabel.isHidden { errorLabel.isHidden = true }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCancel()
            return true
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            submit()
        case kVK_Escape:
            onCancel()
        default:
            super.keyDown(with: event)
        }
    }
}

extension CanvasView {
    /// Opens a reusable non-blocking glass prompt modal replacing `NSAlert.runModal()` text dialogs.
    @discardableResult
    func showGlassPrompt(
        title: String,
        subtitle: String,
        initialText: String = "",
        placeholder: String = "",
        confirmTitle: String = "OK",
        cancelTitle: String = Copy.Strip.cancel,
        validate: ((String) -> String?)? = nil,
        onConfirm: @escaping (String) -> Void
    ) -> GlassPromptView {
        let prompt = GlassPromptView(
            title: title,
            subtitle: subtitle,
            initialText: initialText,
            placeholder: placeholder,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            ink: ink,
            light: Settings.shared.theme.light,
            accentFill: Tokens.accentFill(self),
            onAccent: Tokens.onAccent(self),
            validate: validate,
            onConfirm: { [weak self] text in
                self?.closeModal()
                onConfirm(text)
            },
            onCancel: { [weak self] in
                self?.closeModal()
            })
        openModal(.prompt, prompt)
        prompt.focusField()
        return prompt
    }
}
