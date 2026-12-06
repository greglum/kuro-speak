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
            layout.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -5)
        ])
        let height = view.heightAnchor.constraint(equalToConstant: 248)
        height.priority = .defaultHigh
        height.isActive = true

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2
        dictateButton.configuration = .filled()
        cancelButton.configuration = .tinted()
        cancelButton.configuration?.title = "Cancel"
        cancelButton.accessibilityLabel = "Cancel recording"
        configure(dictateButton, for: .dictate)
        configure(cancelButton, for: .cancel)
        let controls = UIStackView(arrangedSubviews: [statusLabel, cancelButton, dictateButton])
        controls.spacing = 8
        controls.alignment = .center
        layout.addArrangedSubview(controls)
        controls.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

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
                let shiftKey = key("⇧") { [weak self] in
                    guard let self else { return }
                    shift.toggle()
                    refreshKeys()
                }
                shiftKey.accessibilityLabel = "Shift"
                buttons.insert(shiftKey, at: 0)
                let deleteKey = key("⌫") { [weak self] in self?.textDocumentProxy.deleteBackward() }
                deleteKey.accessibilityLabel = "Delete"
                buttons.append(deleteKey)
            }
            addRow(buttons, to: layout)
        }

        let globe = key("🌐") {}
        globe.accessibilityLabel = "Switch keyboard"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let symbols = key("123") { [weak self] in
            guard let self else { return }
            numbers.toggle()
            refreshKeys()
        }
        symbols.accessibilityLabel = "Toggle letters and numbers"
        addRow([
            globe,
            symbols,
            key("Space") { [weak self] in self?.textDocumentProxy.insertText(" ") },
            key(".") { [weak self] in self?.textDocumentProxy.insertText(".") },
            key("Return") { [weak self] in self?.textDocumentProxy.insertText("\n") }
        ], to: layout)
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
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

    private func configure(_ button: UIButton, for control: Control) {
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            pressedTickets[control] = displayedTicket
        }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in self?.pressedTickets[control] = nil }, for: [.touchCancel, .touchUpOutside])
        button.addAction(UIAction { [weak self] _ in self?.perform(control) }, for: .touchUpInside)
    }

    private func key(_ title: String, action: @escaping @MainActor () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.configuration = .gray()
        button.configuration?.contentInsets = .zero
        button.configuration?.title = title
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func addRow(_ buttons: [UIButton], to layout: UIStackView) {
        let row = UIStackView(arrangedSubviews: buttons)
        row.distribution = .fillEqually
        row.spacing = 4
        layout.addArrangedSubview(row)
        row.heightAnchor.constraint(equalToConstant: 43).isActive = true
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
    }

    private func refresh() {
        displayedTicket = nil
        guard hasFullAccess else {
            sendError = nil
            completedInsertion = nil
            pendingInsertion = nil
            show("Allow Full Access in Settings to connect.", button: "Dictate", enabled: false)
            return
        }
        guard let transport, let status = transport.status() else {
            sendError = nil
            completedInsertion = nil
            pendingInsertion = nil
            show("Start a keyboard session in Kuro Speak.", button: "Dictate", enabled: false)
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
                completedInsertion = (delivery.claim, ContinuousClock.now.advanced(by: .seconds(2)))
                textDocumentProxy.insertText(delivery.text)
                // A lost completion still expires on the host.
                try? transport.send(.init(ticket: status.ticket, action: .completeInsertion(delivery.claim)))
                show("Transcript inserted", button: "Wait", enabled: false)
                return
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
        switch status.phase {
        case .ready:
            if status.message == nil, let completed = completedInsertion, ContinuousClock.now < completed.until {
                show("Transcript inserted", button: "Dictate", symbol: "mic.fill")
            } else {
                completedInsertion = nil
                show(status.message ?? "Microphone session active", button: "Dictate", symbol: "mic.fill")
            }
        case .recording:
            completedInsertion = nil
            show("Recording…", button: "Finish", symbol: "stop.fill", canCancel: true)
        case .processing:
            completedInsertion = nil
            show("Transcribing…", button: "Wait", enabled: false)
        case .result:
            completedInsertion = nil
            show("Transcript ready", button: "Insert")
        case .delivering:
            if status.delivery?.claim == completedInsertion?.claim {
                show("Transcript inserted", button: "Wait", enabled: false)
            } else {
                completedInsertion = nil
                show("Finishing keyboard insertion…", button: "Wait", enabled: false)
            }
        case .recovery:
            completedInsertion = nil
            show("Check the draft. Open Kuro Speak to recover the transcript.", button: "Insert", enabled: false)
        case .failed:
            completedInsertion = nil
            show(status.message ?? "Transcription failed.", button: "Retry")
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
    }
}
