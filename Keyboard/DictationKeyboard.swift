import UIKit

final class DictationKeyboard: UIInputViewController {
    private struct InsertionRequest {
        let claim = UUID()
        let document: UUID
        let resultTicket: UUID
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    }

    private let transport = KeyboardSession()
    private let statusLabel = UILabel()
    private let dictateButton = UIButton(type: .system)
    private var shift = false
    private var numbers = false
    private var keys: [(button: UIButton, letter: String, alternate: String)] = []
    private var poller: Task<Void, Never>?
    private var displayedTicket: UUID?
    private var pressedTicket: UUID?
    private var requested: (ticket: UUID, until: ContinuousClock.Instant)?
    private var pendingInsertion: InsertionRequest?
    private var isVisible = false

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
        dictateButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            pressedTicket = displayedTicket
        }, for: .touchDown)
        dictateButton.addAction(UIAction { [weak self] _ in self?.pressedTicket = nil }, for: [.touchCancel, .touchUpOutside])
        dictateButton.addAction(UIAction { [weak self] _ in self?.dictate() }, for: .touchUpInside)
        let controls = UIStackView(arrangedSubviews: [statusLabel, dictateButton])
        controls.spacing = 8
        controls.alignment = .center
        dictateButton.setContentHuggingPriority(.required, for: .horizontal)
        dictateButton.setContentCompressionResistancePriority(.required, for: .horizontal)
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
        pressedTicket = nil
        pendingInsertion = nil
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
            pendingInsertion = nil
            show("Allow Full Access in Settings to connect.", button: "Dictate", enabled: false)
            return
        }
        guard let transport, let status = transport.status() else {
            pendingInsertion = nil
            show("Start a keyboard session in Prompt Dictation.", button: "Dictate", enabled: false)
            return
        }
        if let pending = pendingInsertion {
            if !isVisible || view.window == nil || textDocumentProxy.documentIdentifier != pending.document ||
                ContinuousClock.now >= pending.deadline {
                pendingInsertion = nil
            } else if status.phase == .delivering, let delivery = status.delivery,
                      delivery.claim == pending.claim, Date.now < delivery.expiresAt {
                pendingInsertion = nil
                textDocumentProxy.insertText(delivery.text)
                // A lost completion still expires on the host.
                try? transport.send(.init(ticket: status.ticket, action: .completeInsertion(delivery.claim)))
                show("Transcript inserted", button: "Wait", enabled: false)
                return
            } else if status.ticket == pending.resultTicket {
                show("Waiting for Prompt Dictation…", button: "Wait", enabled: false)
                return
            } else {
                pendingInsertion = nil
            }
        }
        if let requested, requested.ticket == status.ticket, ContinuousClock.now < requested.until {
            show("Waiting for Prompt Dictation…", button: "Wait", enabled: false)
            return
        }
        requested = nil
        displayedTicket = status.ticket
        switch status.phase {
        case .ready: show("Microphone session active", button: "Dictate", symbol: "mic.fill")
        case .recording: show("Recording…", button: "Finish", symbol: "stop.fill")
        case .processing: show("Transcribing…", button: "Wait", enabled: false)
        case .result: show("Transcript ready", button: "Insert")
        case .delivering: show("Finishing keyboard insertion…", button: "Wait", enabled: false)
        case .recovery: show("Check the draft. Open Prompt Dictation to recover the transcript.", button: "Insert", enabled: false)
        case .failed: show(status.message ?? "Transcription failed.", button: "Retry")
        }
    }

    private func dictate() {
        let intendedTicket = pressedTicket ?? displayedTicket
        pressedTicket = nil
        // A delayed tap should never perform the next phase's action.
        guard hasFullAccess, let transport, let status = transport.status(),
              intendedTicket == status.ticket, displayedTicket == status.ticket else {
            refresh()
            return
        }
        let action: KeyboardSession.Command.Action
        var insertion: InsertionRequest?
        switch status.phase {
        case .ready, .failed: action = .start
        case .recording: action = .stop
        case .result:
            guard isVisible, view.window != nil else { return }
            let request = InsertionRequest(document: textDocumentProxy.documentIdentifier, resultTicket: status.ticket)
            insertion = request
            action = .insert(request.claim)
        case .processing, .delivering, .recovery: return
        }
        do {
            try transport.send(.init(ticket: status.ticket, action: action))
            pendingInsertion = insertion
            requested = (status.ticket, ContinuousClock.now.advanced(by: .seconds(2)))
            refresh()
        } catch {
            show("Could not connect to Prompt Dictation.", button: "Retry")
        }
    }

    private func show(_ text: String, button: String, enabled: Bool = true, symbol: String? = nil) {
        statusLabel.text = text
        dictateButton.configuration?.title = button
        dictateButton.configuration?.image = symbol.flatMap { UIImage(systemName: $0) }
        dictateButton.configuration?.imagePadding = 6
        dictateButton.isEnabled = enabled
    }
}
