import UIKit

extension DictationKeyboard {
    func refresh() {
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
            show("Could not connect to Kuro Speak.", button: "Retry", announce: status.phase != .recording)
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
                    textDocumentProxy.insertText((needsLeadingSpace(before: text) ? " " : "") + text + (needsTrailingSpace(after: text) ? " " : ""))
                    // A lost completion still expires on the host.
                    try? transport.send(.init(ticket: status.ticket, action: .completeInsertion(delivery.claim)))
                    show("Transcript inserted", button: "Done", enabled: false)
                    return
                }
            } else if status.ticket == pending.resultTicket {
                show("Inserting transcript…", button: "Inserting", enabled: false, announce: false)
                return
            } else {
                pendingInsertion = nil
            }
        }
        if let requested, requested.ticket == status.ticket, ContinuousClock.now < requested.until {
            show(requested.status, button: requested.button, enabled: false, announce: false)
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
        case .recording:
            // Not announced: VoiceOver would speak into the live microphone.
            lastAnnouncement = nil
            show("Recording… Stops after 3 minutes.", button: "Finish", symbol: "stop.fill", canCancel: true, announce: false)
        case .processing:
            show(status.message ?? "Transcribing…", button: "Working", enabled: false)
        case .result:
            // A message carried over from processing (the 3-minute limit) must still say the transcript is ready,
            // and that part goes first so a truncated line keeps it.
            show(status.message.map { "Transcript ready. \($0)" } ?? "Transcript ready", button: "Insert")
        case .delivering:
            if status.delivery?.claim == completedInsertion?.claim {
                show("Transcript inserted", button: "Done", enabled: false)
            } else {
                completedInsertion = nil
                show("Finishing keyboard insertion…", button: "Inserting", enabled: false)
            }
        case .recovery:
            let partial = status.message == KeyboardSession.partialMessage
            show("\(partial ? "Speech recognition failed." : "Check the draft.") Open Kuro Speak to recover the transcript.", button: "Insert", enabled: false)
        case .failed:
            show(status.message ?? "Transcription failed.", button: "Dictate", symbol: "mic.fill")
        }
    }

    /// While Retry is shown, the main button repeats the control whose send failed.
    func intent(for control: Control) -> Control {
        if control == .dictate, let sendError, sendError.ticket == displayedTicket { sendError.control } else { control }
    }

    func perform(_ control: Control) {
        let intendedTicket = pressedTickets.removeValue(forKey: control) ?? displayedTicket
        let effectiveControl = intent(for: control)
        let intendedControl = control == .dictate ? pressedIntent ?? effectiveControl : effectiveControl
        if control == .dictate { pressedIntent = nil }
        // A delayed tap should never perform the next phase's action.
        guard hasFullAccess, let transport, let status = transport.status(),
              intendedTicket == status.ticket, displayedTicket == status.ticket, intendedControl == effectiveControl else {
            refresh()
            return
        }
        let pending: (action: KeyboardSession.Command.Action, status: String, button: String)
        var insertion: InsertionRequest?
        switch (effectiveControl, status.phase) {
        case (.cancel, .recording):
            pending = (.cancelRecording, "Canceling recording…", "Canceling")
        case (.dictate, .ready), (.dictate, .failed):
            pending = (.start, "Starting recording…", "Starting")
        case (.dictate, .recording):
            pending = (.stop, "Finishing recording…", "Stopping")
        case (.dictate, .result):
            guard isVisible, view.window != nil else { return }
            let request = InsertionRequest(document: textDocumentProxy.documentIdentifier, resultTicket: status.ticket)
            insertion = request
            pending = (.insert(request.claim), "Inserting transcript…", "Inserting")
        default: return
        }
        do {
            try transport.send(.init(ticket: status.ticket, action: pending.action))
            sendError = nil
            pendingInsertion = insertion
            requested = (status.ticket, pending.status, pending.button, ContinuousClock.now.advanced(by: .seconds(2)))
            refresh()
        } catch {
            sendError = (status.ticket, effectiveControl, ContinuousClock.now.advanced(by: .seconds(2)))
            show("Could not connect to Kuro Speak.", button: "Retry", announce: status.phase != .recording)
        }
    }

    func show(
        _ text: String,
        button: String,
        enabled: Bool = true,
        symbol: String? = nil,
        canCancel: Bool = false,
        announce: Bool = true
    ) {
        statusLabel.text = text
        dictateButton.configuration?.title = button
        dictateButton.configuration?.image = symbol.flatMap { UIImage(systemName: $0) }
        dictateButton.configuration?.imagePadding = 6
        dictateButton.isEnabled = enabled
        dictateButton.accessibilityValue = canCancel ? "Recording" : nil
        cancelButton.isHidden = !canCancel
        if announce, isVisible, text != lastAnnouncement {
            lastAnnouncement = text
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: text)
            }
        }
    }

    /// A transcript that follows a word or closing mark would run into it ("done.Next"), so it gets one space.
    /// A selection, a cursor inside a word, an address field, or no readable text leaves the transcript as is.
    private func needsLeadingSpace(before text: String) -> Bool {
        let proxy = textDocumentProxy
        guard let context = proxy.documentContextBeforeInput, let previous = context.last, let first = text.first,
              proxy.selectedText?.isEmpty ?? true, proxy.keyboardType != .URL, proxy.keyboardType != .emailAddress,
              proxy.documentContextAfterInput?.first.map({ $0.isLetter || $0.isNumber }) != true else { return false }
        // "$12." then "50 per person" is one number, not a new sentence.
        if ".,".contains(previous), first.isNumber, context.dropLast().last?.isNumber == true { return false }
        return (previous.isLetter || previous.isNumber || ".,;!?)]”".contains(previous))
            && (first.isLetter || first.isNumber || "\"“([".contains(first))
    }

    /// A transcript dictated just before a word ("Hello |world") would run into it, so it gets one space after.
    /// The cursor must follow whitespace or start the text; the other exclusions match the leading space.
    private func needsTrailingSpace(after text: String) -> Bool {
        let proxy = textDocumentProxy
        guard let next = proxy.documentContextAfterInput?.first, next.isLetter || next.isNumber, let last = text.last,
              let context = proxy.documentContextBeforeInput, context.last?.isWhitespace ?? true,
              proxy.selectedText?.isEmpty ?? true, proxy.keyboardType != .URL, proxy.keyboardType != .emailAddress else { return false }
        return last.isLetter || last.isNumber || ".,;!?)]”".contains(last)
    }
}
