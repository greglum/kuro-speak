import UIKit

final class DictationKeyboard: UIInputViewController {
    private enum Control: Hashable { case dictate, cancel }

    private struct InsertionRequest {
        let claim = UUID()
        let document: UUID
        let resultTicket: UUID
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    }

    private let transport = KeyboardSession()
    private let controlsStack = UIStackView()
    private let actionsStack = UIStackView()
    private let statusLabel = UILabel()
    private let dictateButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private var shift = false
    private var numbers = false
    private var keys: [(button: UIButton, letter: String, alternate: String)] = []
    private var poller: Task<Void, Never>?
    private var displayedTicket: UUID?
    private var pressedTickets: [Control: UUID] = [:]
    private var requested: (ticket: UUID, until: ContinuousClock.Instant)?
    private var pendingInsertion: InsertionRequest?
    private var isVisible = false
    private var globeControl: (button: UIButton, width: NSLayoutConstraint)?
    private var symbolsButton: UIButton?
    private var returnButton: UIButton?
    private var shiftButton: UIButton?
    private var deleteRepeatTask: Task<Void, Never>?
    private var didRepeatDelete = false
    private var lastAnnouncement: String?
    private var rowHeightConstraints: [NSLayoutConstraint] = []
    private var completedInsertion: (claim: UUID, until: ContinuousClock.Instant)?
    private var sendError: (ticket: UUID, control: Control, until: ContinuousClock.Instant)?

    override func viewDidLoad() {
        super.viewDidLoad()
        let layout = UIStackView()
        layout.axis = .vertical
        layout.spacing = 5
        layout.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(layout)
        NSLayoutConstraint.activate([
            layout.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
            layout.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            layout.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            layout.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5)
        ])

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        dictateButton.configuration = .filled()
        dictateButton.configuration?.titleLineBreakMode = .byTruncatingTail
        cancelButton.configuration = .tinted()
        cancelButton.configuration?.titleLineBreakMode = .byTruncatingTail
        cancelButton.configuration?.title = "Cancel"
        cancelButton.accessibilityLabel = "Cancel recording"
        configure(dictateButton, for: .dictate)
        configure(cancelButton, for: .cancel)
        actionsStack.addArrangedSubview(cancelButton)
        actionsStack.addArrangedSubview(dictateButton)
        actionsStack.spacing = 8
        controlsStack.addArrangedSubview(statusLabel)
        controlsStack.addArrangedSubview(actionsStack)
        controlsStack.spacing = 8
        layout.addArrangedSubview(controlsStack)
        controlsStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        for (letters, alternates) in [
            ("qwertyuiop", "1234567890"), ("asdfghjkl", "@#$%&-+()"), ("zxcvbnm", "!?'\"/:;")
        ] {
            var buttons = zip(letters, alternates).map { pair in
                let (letter, alternate) = (String(pair.0), String(pair.1))
                let button = key(letter) { [weak self] in self?.type(letter, alternate: alternate) }
                keys.append((button, letter, alternate))
                return button
            }
            if letters == "zxcvbnm" {
                let shiftKey = key("⇧", label: "Shift") { [weak self] in
                    guard let self else { return }
                    shift.toggle()
                    refreshKeys()
                }
                shiftButton = shiftKey
                buttons.insert(shiftKey, at: 0)
                let deleteKey = key("⌫", label: "Delete") {}
                configureDelete(deleteKey)
                buttons.append(deleteKey)
            }
            addRow(buttons, to: layout)
        }

        let globe = key("🌐", label: "Switch keyboard") {}
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let symbols = key("123", label: "Toggle letters and numbers") { [weak self] in
            guard let self else { return }
            numbers.toggle()
            refreshKeys()
        }
        symbolsButton = symbols
        let comma = key(",", label: "Comma") { [weak self] in self?.textDocumentProxy.insertText(",") }
        let space = key("Space", label: "Space") { [weak self] in self?.textDocumentProxy.insertText(" ") }
        let period = key(".", label: "Period") { [weak self] in self?.textDocumentProxy.insertText(".") }
        let returnKey = key("Return", label: "Return") { [weak self] in self?.textDocumentProxy.insertText("\n") }
        returnButton = returnKey
        addRow([globe, symbols, comma, space, period, returnKey], distribution: .fill, to: layout)
        space.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)
        let globeWidth = globe.widthAnchor.constraint(equalTo: symbols.widthAnchor)
        globeControl = (globe, globeWidth)
        for constraint in [
            symbols.widthAnchor.constraint(greaterThanOrEqualToConstant: 40), globeWidth,
            comma.widthAnchor.constraint(equalTo: symbols.widthAnchor), period.widthAnchor.constraint(equalTo: symbols.widthAnchor),
            returnKey.widthAnchor.constraint(equalTo: symbols.widthAnchor, multiplier: 1.5), space.widthAnchor.constraint(greaterThanOrEqualTo: symbols.widthAnchor, multiplier: 2.2)
        ] { constraint.priority = UILayoutPriority(999); constraint.isActive = true }
        updateAdaptiveLayout()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitVerticalSizeClass.self]) { (self: Self, _) in
            self.updateAdaptiveLayout()
        }
        refreshKeys()
        refresh()
        updateReturnKeyTitle()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if let (globe, width) = globeControl, globe.isHidden == needsInputModeSwitchKey {
            if !needsInputModeSwitchKey { width.isActive = false }
            globe.isHidden = !needsInputModeSwitchKey
            if needsInputModeSwitchKey { width.isActive = true }
        }
        updateAdaptiveLayout()
    }

    private func updateAdaptiveLayout() {
        let compact = traitCollection.verticalSizeClass == .compact
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let stacked = large && !compact
        controlsStack.maximumContentSizeCategory = compact ? .large : .accessibilityMedium
        controlsStack.axis = stacked ? .vertical : .horizontal
        controlsStack.alignment = stacked ? .fill : .center
        actionsStack.axis = controlsStack.axis
        actionsStack.alignment = controlsStack.alignment
        statusLabel.numberOfLines = compact ? 1 : (large ? 3 : 2)
        rowHeightConstraints.forEach { $0.constant = compact ? 36 : 43 }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        updateReturnKeyTitle()
        poller?.cancel()
        poller = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
                guard let self else { return }
                refresh()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        poller?.cancel()
        poller = nil
        stopDeleteRepeat()
        lastAnnouncement = nil
        pressedTickets.removeAll()
        pendingInsertion = nil
        completedInsertion = nil
        sendError = nil
    }

    override func selectionWillChange(_ textInput: (any UITextInput)?) {
        super.selectionWillChange(textInput)
        pendingInsertion = nil
    }

    override func textWillChange(_ textInput: (any UITextInput)?) {
        super.textWillChange(textInput)
        pendingInsertion = nil
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        updateReturnKeyTitle()
    }

    private func updateReturnKeyTitle() {
        let titles: [UIReturnKeyType: String] = [
            .search: "Search", .send: "Send", .go: "Go", .done: "Done", .next: "Next",
            .join: "Join", .continue: "Continue", .route: "Route", .google: "Search", .yahoo: "Search", .emergencyCall: "Call"
        ]
        let title = textDocumentProxy.returnKeyType.flatMap { titles[$0] } ?? "Return"
        returnButton?.configuration?.title = title
        returnButton?.accessibilityLabel = title
    }

    private func configure(_ button: UIButton, for control: Control) {
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.addAction(UIAction { [weak self] _ in self?.pressedTickets[control] = self?.displayedTicket }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in self?.pressedTickets[control] = nil }, for: [.touchCancel, .touchUpOutside])
        button.addAction(UIAction { [weak self] _ in self?.perform(control) }, for: .touchUpInside)
    }

    private func key(_ title: String, label: String? = nil, action: @escaping @MainActor () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.gray()
        config.contentInsets = .zero
        config.title = title
        config.titleLineBreakMode = .byTruncatingTail
        button.configuration = config
        button.maximumContentSizeCategory = .large
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.75
        if let label { button.accessibilityLabel = label }
        button.accessibilityTraits.insert(.keyboardKey)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func configureDelete(_ button: UIButton) {
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            stopDeleteRepeat()
            deleteRepeatTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                while !Task.isCancelled {
                    guard let self else { return }
                    didRepeatDelete = true
                    textDocumentProxy.deleteBackward()
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }
        }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let shouldDelete = !didRepeatDelete
            stopDeleteRepeat()
            if shouldDelete { textDocumentProxy.deleteBackward() }
        }, for: .touchUpInside)
        button.addAction(UIAction { [weak self] _ in self?.deleteRepeatTask?.cancel(); self?.deleteRepeatTask = nil }, for: .touchDragExit)
        button.addAction(UIAction { [weak self] _ in self?.stopDeleteRepeat() }, for: [.touchUpOutside, .touchCancel])
    }

    private func stopDeleteRepeat() {
        deleteRepeatTask?.cancel()
        deleteRepeatTask = nil
        didRepeatDelete = false
    }

    private func addRow(_ buttons: [UIButton], distribution: UIStackView.Distribution = .fillEqually, to layout: UIStackView) {
        let row = UIStackView(arrangedSubviews: buttons)
        row.distribution = distribution
        row.spacing = 4
        layout.addArrangedSubview(row)
        let height = row.heightAnchor.constraint(equalToConstant: 43)
        height.priority = .defaultHigh
        height.isActive = true
        rowHeightConstraints.append(height)
    }

    private func type(_ letter: String, alternate: String) {
        textDocumentProxy.insertText(numbers ? alternate : shift ? letter.uppercased() : letter)
        if shift {
            shift = false
            refreshKeys()
        }
    }

    private func refreshKeys() {
        for (button, letter, alternate) in keys {
            button.configuration?.title = numbers ? alternate : shift ? letter.uppercased() : letter
        }
        symbolsButton?.configuration?.title = numbers ? "ABC" : "123"
        let shiftActive = !numbers && shift
        shiftButton?.isEnabled = !numbers
        shiftButton?.accessibilityValue = shiftActive ? "on" : "off"
        if shiftActive { shiftButton?.accessibilityTraits.insert(.selected) } else { shiftButton?.accessibilityTraits.remove(.selected) }
    }

    private func refresh() {
        displayedTicket = nil
        guard hasFullAccess, let transport, let status = transport.status() else {
            sendError = nil
            completedInsertion = nil
            pendingInsertion = nil
            let prompt = hasFullAccess
                ? "Start a keyboard session in Kuro Speak."
                : "Allow Full Access in Settings to connect."
            show(prompt, button: "Dictate", enabled: false)
            return
        }
        if let sendError, sendError.ticket == status.ticket, ContinuousClock.now < sendError.until {
            displayedTicket = status.ticket
            show("Could not connect to Kuro Speak.", button: "Retry")
            return
        }
        sendError = nil
        if let pending = pendingInsertion {
            if !isVisible || view.window == nil || textDocumentProxy.documentIdentifier != pending.document ||
                ContinuousClock.now >= pending.deadline {
                pendingInsertion = nil
            } else if status.phase == .delivering, let delivery = status.delivery,
                      delivery.claim == pending.claim, KeyboardSession.monotonicNow() < delivery.expiresAt {
                pendingInsertion = nil
                requested = nil
                if let text = transport.takeDelivery(for: delivery.claim) {
                    completedInsertion = (delivery.claim, ContinuousClock.now.advanced(by: .seconds(2)))
                    textDocumentProxy.insertText(text)
                    // A lost completion still expires on the host.
                    try? transport.send(.init(ticket: status.ticket, action: .completeInsertion(delivery.claim)))
                    show("Transcript inserted", button: "Wait", enabled: false)
                    return
                }
            } else if status.ticket == pending.resultTicket {
                show("Waiting for Kuro Speak…", button: "Wait", enabled: false)
                return
            } else {
                pendingInsertion = nil
            }
        }
        if let requested, requested.ticket == status.ticket, ContinuousClock.now < requested.until {
            show("Waiting for Kuro Speak…", button: "Wait", enabled: false)
            return
        }
        requested = nil
        displayedTicket = status.ticket
        if status.phase != .ready, status.phase != .delivering {
            completedInsertion = nil
        }
        switch status.phase {
        case .ready:
            if status.message == nil, let completed = completedInsertion, ContinuousClock.now < completed.until {
                show("Transcript inserted", button: "Dictate", symbol: "mic.fill")
            } else {
                completedInsertion = nil
                show(status.message ?? "Microphone session active", button: "Dictate", symbol: "mic.fill")
            }
        case .recording: show("Recording…", button: "Finish", symbol: "stop.fill", canCancel: true)
        case .processing: show("Transcribing…", button: "Wait", enabled: false)
        case .result: show("Transcript ready", button: "Insert")
        case .delivering:
            if status.delivery?.claim == completedInsertion?.claim {
                show("Transcript inserted", button: "Wait", enabled: false)
            } else {
                completedInsertion = nil
                show("Finishing keyboard insertion…", button: "Wait", enabled: false)
            }
        case .recovery: show("Check the draft. Open Kuro Speak to recover the transcript.", button: "Insert", enabled: false)
        case .failed: show(status.message ?? "Transcription failed.", button: "Retry")
        }
    }

    private func perform(_ control: Control) {
        let intendedTicket = pressedTickets.removeValue(forKey: control) ?? displayedTicket
        // A delayed tap should never perform the next phase's action.
        guard hasFullAccess, let transport, let status = transport.status(),
              intendedTicket == status.ticket, displayedTicket == status.ticket else {
            refresh()
            return
        }
        let effectiveControl = (sendError?.ticket == status.ticket && control == .dictate) ? sendError!.control : control
        let action: KeyboardSession.Command.Action
        var insertion: InsertionRequest?
        switch (effectiveControl, status.phase) {
        case (.cancel, .recording): action = .cancelRecording
        case (.dictate, .ready), (.dictate, .failed): action = .start
        case (.dictate, .recording): action = .stop
        case (.dictate, .result):
            guard isVisible, view.window != nil else { return }
            let request = InsertionRequest(document: textDocumentProxy.documentIdentifier, resultTicket: status.ticket)
            insertion = request
            action = .insert(request.claim)
        default: return
        }
        do {
            try transport.send(.init(ticket: status.ticket, action: action))
            sendError = nil
            pendingInsertion = insertion
            requested = (status.ticket, ContinuousClock.now.advanced(by: .seconds(2)))
            refresh()
        } catch {
            sendError = (status.ticket, effectiveControl, ContinuousClock.now.advanced(by: .seconds(2)))
            show("Could not connect to Kuro Speak.", button: "Retry")
        }
    }

    private func show(_ text: String, button: String, enabled: Bool = true, symbol: String? = nil, canCancel: Bool = false) {
        statusLabel.text = text
        dictateButton.configuration?.title = button
        dictateButton.configuration?.image = symbol.flatMap { UIImage(systemName: $0) }
        dictateButton.configuration?.imagePadding = 6
        dictateButton.isEnabled = enabled
        cancelButton.isHidden = !canCancel
        if isVisible, text != lastAnnouncement, text != "Waiting for Kuro Speak…" {
            lastAnnouncement = text
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: text)
            }
        }
    }
}
