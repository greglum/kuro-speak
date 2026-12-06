import UIKit

final class DictationKeyboard: UIInputViewController {
    private let transport = KeyboardSession()
    private let statusLabel = UILabel()
    private let dictateButton = UIButton(type: .system)
    private var shift = false
    private var numbers = false
    private var keys: [(button: UIButton, letter: String, alternate: String)] = []
    private var poller: Task<Void, Never>?
    private var requested: KeyboardSession.Status?
    private var requestedAt = Date.distantPast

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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        poller?.cancel()
        poller = nil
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
        guard hasFullAccess else {
            show("Allow Full Access in Settings to connect.", button: "Dictate", enabled: false)
            return
        }
        guard let status = transport?.status() else {
            show("Start a keyboard session in Prompt Dictation.", button: "Dictate", enabled: false)
            return
        }
        if let requested, requested.session == status.session, requested.phase == status.phase,
           Date.now.timeIntervalSince(requestedAt) < 2 {
            show("Waiting for Prompt Dictation…", button: "Wait", enabled: false)
            return
        }
        requested = nil
        switch status.phase {
        case .ready: show("On-device English", button: "Dictate")
        case .recording: show("Recording…", button: "Finish")
        case .processing: show("Transcribing…", button: "Wait", enabled: false)
        case .result: show("Transcript ready", button: "Insert")
        case .failed: show(status.message ?? "Transcription failed.", button: "Retry")
        }
    }

    private func dictate() {
        guard let transport, let status = transport.status() else { return }
        let action: KeyboardSession.Command.Action
        switch status.phase {
        case .ready, .failed: action = .start
        case .recording: action = .stop
        case .result: action = .discard
        case .processing: return
        }
        do {
            try transport.send(.init(session: status.session, action: action))
            if action == .discard, let text = status.text {
                textDocumentProxy.insertText(text)
            }
            var pending = status
            pending.text = nil
            requested = pending
            requestedAt = .now
            refresh()
        } catch {
            show("Could not connect to Prompt Dictation.", button: "Retry")
        }
    }

    private func show(_ text: String, button: String, enabled: Bool = true) {
        statusLabel.text = text
        dictateButton.configuration?.title = button
        dictateButton.isEnabled = enabled
    }
}
