import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class DictationHUDState {
    enum Phase: Equatable {
        case hidden
        case preparing(message: String)
        case recording(elapsedSeconds: Int, limitSeconds: Int, level: Float, livePreview: String, showLivePreview: Bool, escapeCancelAvailable: Bool, inputNotice: String? = nil)
        case transcribing(message: String)
        case delivered(message: String)
        case recovery(status: String, preview: String)
        case error(message: String)

        /// Identity of the case alone, so timer and level ticks never retrigger a crossfade.
        var caseKey: Int {
            switch self {
            case .hidden: 0
            case .preparing: 1
            case .recording(_, _, _, let preview, let show, _, _): show && !preview.isEmpty ? 3 : 2
            case .transcribing: 4
            case .delivered: 5
            case .recovery: 6
            case .error: 7
            }
        }

        var usesExpandedWidth: Bool {
            switch self {
            case .recording(_, _, _, let preview, let show, _, let notice): (show && !preview.isEmpty) || notice != nil
            case .recovery: true
            default: false
            }
        }
    }

    var phase: Phase = .hidden
    var onStop: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?
    var onCopyRecovery: (@MainActor () -> Void)?
    var onDiscardRecovery: (@MainActor () -> Void)?
    var onRetryInsert: (@MainActor () -> Void)?
    var retryAvailable = true
}

/// Shows the HUD without activating Kuro Speak, so the user's editor keeps focus.
@MainActor final class DictationHUDController {
    private let state = DictationHUDState()
    private let deliveredAutoHide: Duration
    private let errorAutoHide: Duration
    private var panel: FloatingPanel?
    private var host: HUDHostingView?
    private var autoHideTask: Task<Void, Never>?

    var isVisible: Bool { panel?.isVisible ?? false }
    var currentPhase: DictationHUDState.Phase { state.phase }
    /// Hides Retry when inserting again could duplicate text or cannot help.
    var retryAvailable: Bool {
        get { state.retryAvailable }
        set { state.retryAvailable = newValue }
    }

    init(deliveredAutoHide: Duration = .milliseconds(1600), errorAutoHide: Duration = .milliseconds(4000)) {
        self.deliveredAutoHide = deliveredAutoHide
        self.errorAutoHide = errorAutoHide
    }

    isolated deinit {
        autoHideTask?.cancel()
        autoHideTask = nil
        state.phase = .hidden
        state.onStop = nil
        state.onCancel = nil
        state.onCopyRecovery = nil
        state.onDiscardRecovery = nil
        state.onRetryInsert = nil
        if let panel {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.contentViewController = nil
            panel.close()
        }
        panel = nil
        host = nil
    }

    typealias Action = @MainActor () -> Void

    func configureActions(onStop: Action?, onCancel: Action?, onCopyRecovery: Action?,
                          onDiscardRecovery: Action?, onRetryInsert: Action? = nil) {
        (state.onStop, state.onCancel, state.onRetryInsert) = (onStop, onCancel, onRetryInsert)
        (state.onCopyRecovery, state.onDiscardRecovery) = (onCopyRecovery, onDiscardRecovery)
    }

    func update(_ phase: DictationHUDState.Phase) {
        autoHideTask?.cancel()
        autoHideTask = nil
        guard phase != .hidden else { return hide() }
        let previousCase = state.phase.caseKey
        state.phase = phase
        let (panel, host) = ensurePanel()
        if previousCase != phase.caseKey {
            host.rootView = DictationHUDView(state: state)
        }
        host.layoutSubtreeIfNeeded()
        let fit = host.fittingSize
        let size = NSSize(width: fit.width.rounded(.up), height: fit.height.rounded(.up))
        let wasVisible = panel.isVisible
        let screen = (wasVisible ? panel.screen : nil)
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let x = max(visible.minX, (visible.midX - size.width / 2).rounded())
            let frame = NSRect(origin: NSPoint(x: x, y: visible.minY + KuroDesign.hudBottomMargin), size: size)
            if frame != panel.frame { panel.setFrame(frame, display: true) }
        }
        scheduleAutoHideIfNeeded(for: phase)
        guard !wasVisible else { return }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        guard animate else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = KuroDesign.panelEnterDuration
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        autoHideTask?.cancel()
        autoHideTask = nil
        state.phase = .hidden
        panel?.orderOut(nil)
    }

    private func scheduleAutoHideIfNeeded(for phase: DictationHUDState.Phase) {
        let delay: Duration? = switch phase {
        case .delivered: deliveredAutoHide
        case .error: errorAutoHide
        default: nil
        }
        guard let delay else { return }
        autoHideTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func ensurePanel() -> (FloatingPanel, HUDHostingView) {
        if let panel, let host { return (panel, host) }
        let newHost = HUDHostingView(rootView: DictationHUDView(state: state))
        newHost.sizingOptions = []
        let newPanel = FloatingPanel(content: newHost)
        (panel, host) = (newPanel, newHost)
        return (newPanel, newHost)
    }
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(content: NSView) {
        let rect = NSRect(x: 0, y: 0, width: KuroDesign.hudMinWidth, height: 48)
        super.init(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        contentView = content
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }
}

/// Accepts the first click so HUD buttons work while another app stays active.
private final class HUDHostingView: NSHostingView<DictationHUDView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Ideal width clamped to `min...max`, text wrapped at that width; ignores the proposal so the
/// panel frame never feeds back into layout.
private struct ClampedWidth: Layout {
    let min: CGFloat
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = Swift.min(Swift.max(subviews.first?.sizeThatFits(.unspecified).width ?? min, min), max)
        let height = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct DictationHUDView: View {
    let state: DictationHUDState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: KuroDesign.pill, style: .continuous) }

    var body: some View {
        let maxWidth = state.phase.usesExpandedWidth ? KuroDesign.hudExpandedMaxWidth : KuroDesign.hudMaxWidth
        ClampedWidth(min: KuroDesign.hudMinWidth, max: maxWidth) {
            ZStack { content.id(state.phase.caseKey).transition(.opacity) }
                .padding(.horizontal, KuroDesign.lg)
                .padding(.vertical, KuroDesign.sm + KuroDesign.xs)
        }
        .animation(KuroDesign.animation(reduceMotion: reduceMotion), value: state.phase.caseKey)
        .background {
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .overlay { shape.strokeBorder(KuroDesign.hairlineBorder, lineWidth: 1) }
            } else {
                Color.clear.glassEffect(.regular, in: shape)
            }
        }
        .foregroundStyle(KuroDesign.primaryText)
        .accessibilityElement(children: .contain).accessibilityLabel("Dictation")
    }

    @ViewBuilder private var content: some View {
        switch state.phase {
        case .hidden: EmptyView()
        case .preparing(let message), .transcribing(let message):
            compact(message, cancellable: true) { ProgressView().controlSize(.small) }
        case let .recording(elapsed, limit, level, preview, showPreview, escape, notice):
            VStack(alignment: .leading, spacing: KuroDesign.sm) {
                if let notice {
                    HStack(spacing: KuroDesign.sm) {
                        symbol("exclamationmark.triangle.fill", KuroDesign.warningTint)
                        Text(notice).font(.caption).lineLimit(2)
                    }
                    .accessibilityElement(children: .combine)
                }
                if showPreview && !preview.isEmpty {
                    secondaryLines(preview, label: "Live preview").truncationMode(.head)
                }
                recordingRow(elapsed: elapsed, limit: limit, level: level, escape: escape)
            }
        case .delivered(let message):
            compact(message) { symbol("checkmark.circle.fill", KuroDesign.successTint) }
        case let .recovery(status, preview): recovery(status: status, preview: preview)
        case .error(let message):
            compact(message) { symbol("exclamationmark.triangle.fill", KuroDesign.errorTint) }
        }
    }

    private func recordingRow(elapsed: Int, limit: Int, level: Float, escape: Bool) -> some View {
        let warning = limit > 0 && limit - elapsed <= 15
        return HStack(spacing: KuroDesign.md) {
            Circle().fill(KuroDesign.recordingTint).frame(width: KuroDesign.sm, height: KuroDesign.sm)
                .accessibilityHidden(true)
            Text("\(clock(elapsed)) / \(clock(limit))")
                .font(.system(.callout, design: .monospaced).weight(.medium)).monospacedDigit()
                .foregroundStyle(warning ? KuroDesign.warningTint : KuroDesign.primaryText)
                .accessibilityLabel("Recording time").accessibilityValue("\(spoken(elapsed)) of \(spoken(limit))")
            LevelMeter(level: level, reduceMotion: reduceMotion)
            Spacer(minLength: KuroDesign.xs)
            action("Finish", "stop.fill", prominent: true, tint: KuroDesign.errorTint, foreground: KuroDesign.errorForeground, hint: "Stops recording and transcribes it.") { state.onStop?() }
            action("Cancel", "xmark", badge: escape ? "esc" : nil,
                   hint: escape ? "Discards the recording. You can also press Escape." : "Discards the recording.") {
                state.onCancel?()
            }
        }
    }

    private func recovery(status: String, preview: String) -> some View {
        VStack(alignment: .leading, spacing: KuroDesign.sm) {
            HStack(spacing: KuroDesign.sm) {
                symbol("exclamationmark.bubble.fill", KuroDesign.warningTint)
                Text(status).font(.callout.weight(.medium)).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            secondaryLines(preview, label: "Transcript")
            HStack(spacing: KuroDesign.sm) {
                Spacer(minLength: 0)
                if state.retryAvailable, let retry = state.onRetryInsert {
                    action("Retry", "arrow.clockwise", hint: "Tries to insert the transcript again.") { retry() }
                }
                action("Dismiss", "xmark", hint: "Closes this message. The transcript stays in Recent Dictations.") { state.onDiscardRecovery?() }
                action("Copy", "doc.on.doc", prominent: true, tint: KuroDesign.primaryTint, foreground: KuroDesign.primaryForeground, hint: "Copies the transcript to paste it.") {
                    state.onCopyRecovery?()
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func compact(_ message: String, cancellable: Bool = false, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: KuroDesign.sm) {
            icon().accessibilityHidden(true)
            Text(message).font(.callout.weight(.medium)).lineLimit(2)
            if cancellable, let cancel = state.onCancel {
                Spacer(minLength: KuroDesign.sm)
                action("Cancel", "xmark", hint: "Stops this dictation.") { cancel() }
            }
        }
    }

    private func action(_ title: String, _ systemImage: String, prominent: Bool = false,
                        tint: Color = KuroDesign.primaryTint, foreground: Color? = nil, badge: String? = nil,
                        hint: String, perform: @escaping DictationHUDController.Action) -> some View {
        Button(action: perform) {
            HStack(spacing: KuroDesign.xs) {
                if let foreground {
                    Label(title, systemImage: systemImage).foregroundStyle(foreground)
                } else {
                    Label(title, systemImage: systemImage)
                }
                if let badge { Text(badge).font(.caption2.weight(.medium)).foregroundStyle(KuroDesign.secondaryText) }
            }
        }
            .modifier(HUDButtonStyle(prominent: prominent, tint: tint, reduceTransparency: reduceTransparency))
            .accessibilityLabel(title).accessibilityHint(hint)
    }

    private func secondaryLines(_ text: String, label: String) -> some View {
        Text(text).font(.callout).foregroundStyle(KuroDesign.secondaryText).lineLimit(2)
            .accessibilityLabel(label).accessibilityValue(text)
    }

    private func symbol(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name).foregroundStyle(tint).font(.body.weight(.semibold)).accessibilityHidden(true)
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d", max(seconds, 0) / 60, max(seconds, 0) % 60)
    }

    private func spoken(_ seconds: Int) -> String {
        Duration.seconds(max(seconds, 0)).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }
}

private struct HUDButtonStyle: ViewModifier {
    let prominent: Bool
    let tint: Color
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        let base = content.controlSize(.regular).buttonBorderShape(.capsule)
        switch (prominent, reduceTransparency) {
        case (true, false): base.buttonStyle(.glassProminent).tint(tint)
        case (false, false): base.buttonStyle(.glass)
        case (true, true): base.buttonStyle(.borderedProminent).tint(tint)
        case (false, true): base.buttonStyle(.bordered)
        }
    }
}

/// Bars driven only by `level`. Under Reduce Motion heights stay fixed and only the lit count changes.
private struct LevelMeter: View {
    let level: Float
    let reduceMotion: Bool
    private let profile: [CGFloat] = [0.45, 0.7, 0.9, 1, 0.9, 0.7, 0.45]

    var body: some View {
        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        let value = CGFloat(clamped)
        let lit = Int((value * CGFloat(KuroDesign.meterBarCount)).rounded())
        HStack(alignment: .center, spacing: KuroDesign.meterBarWidth) {
            ForEach(0..<KuroDesign.meterBarCount, id: \.self) { index in
                Capsule().fill(KuroDesign.recordingTint.opacity(reduceMotion && index >= lit ? 0.25 : 1))
                    .frame(width: KuroDesign.meterBarWidth, height: height(index, value))
            }
        }
        .frame(height: KuroDesign.meterBarMaxHeight)
        .animation(KuroDesign.animation(reduceMotion: reduceMotion, duration: KuroDesign.meterResponseDuration),
                   value: clamped)
        .accessibilityElement(children: .ignore).accessibilityLabel("Input level")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
    }

    private func height(_ index: Int, _ value: CGFloat) -> CGFloat {
        if reduceMotion { return KuroDesign.meterBarMaxHeight * 0.6 }
        let span = KuroDesign.meterBarMaxHeight - KuroDesign.meterBarMinHeight
        return KuroDesign.meterBarMinHeight + span * min(value * profile[index % profile.count], 1)
    }
}
