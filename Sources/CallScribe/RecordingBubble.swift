import AppKit
import Combine
import SwiftUI

/// The recording bubble's window (DICT-13): a borderless, non-activating floating panel that never
/// becomes key or main, so the app being typed into stays in front with its cursor.
final class RecordingBubblePanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 44),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A click on the bubble's close button works without first activating the panel.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// What the bubble view draws; RecordingBubble updates it.
@MainActor
final class RecordingBubbleModel: ObservableObject {
    @Published var phase: BubblePhase = .hidden
    @Published var wave = WaveBuffer()
    @Published var elapsed = "0:00"
    var onClose: () -> Void = {}
}

/// Shows and hides the bubble from DictationController's state (DICT-13). Wired once at launch,
/// right after the controller is configured. It only orders the panel in and out; it never makes
/// it key and never activates the app.
@MainActor
final class RecordingBubble {
    static let shared = RecordingBubble()

    private let model = RecordingBubbleModel()
    private var panel: RecordingBubblePanel?
    private var controller: DictationController?
    private var watching: AnyCancellable?
    private var last: (state: Dictation.State, message: String?) = (.off, nil)
    private var levelTimer: Timer?
    private var hideTimer: Timer?

    /// Wave samples per second.
    static let sampleHz = 30.0

    func install(controller: DictationController) {
        guard self.controller == nil else { return }
        self.controller = controller
        last = (controller.state, controller.message)
        model.onClose = { [weak self] in self?.closeTapped() }
        // objectWillChange fires before the change; read the new values on the next turn.
        watching = controller.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
        }
    }

    private func update() {
        guard let controller else { return }
        let now = (state: controller.state, message: controller.message)
        let next = BubblePhase.next(from: last, to: now, mode: controller.mode, current: model.phase)
        last = now
        apply(next)
    }

    private func apply(_ phase: BubblePhase) {
        guard phase != model.phase else { return }
        let wasListening: Bool = { if case .listening = model.phase { return true } else { return false } }()
        model.phase = phase
        hideTimer?.invalidate()
        hideTimer = nil
        switch phase {
        case .hidden:
            stopSampling()
            panel?.orderOut(nil)
            return
        case .listening:
            if !wasListening { startSampling() }
        case .typing:
            stopSampling()
        case .message:
            stopSampling()
            hideTimer = Timer.scheduledTimer(withTimeInterval: BubblePhase.messageSeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.messageTimedOut() }
            }
        }
        show()
    }

    private func messageTimedOut() {
        if case .message = model.phase { apply(.hidden) }
    }

    private func closeTapped() {
        switch model.phase {
        case .listening:
            DictationLog.logger.info("bubble close: stop")
            controller?.stopFromWidget()
        case .message:
            apply(.hidden)
        default:
            break
        }
    }

    // MARK: Wave and time

    private func startSampling() {
        model.wave.reset()
        model.elapsed = "0:00"
        levelTimer?.invalidate()
        let timer = Timer(timeInterval: 1 / Self.sampleHz, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common) // keeps ticking while a menu is tracking
        levelTimer = timer
    }

    private func stopSampling() {
        levelTimer?.invalidate()
        levelTimer = nil
    }

    private func sample() {
        guard let controller else { return }
        model.wave.push(controller.takeLevel())
        if case .listening(true) = model.phase {
            let since = controller.listeningSince.map { Date().timeIntervalSince($0) } ?? 0
            let text = BubblePlacement.elapsed(since)
            if text != model.elapsed { model.elapsed = text }
        }
    }

    // MARK: Window

    private func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel)
        if !panel.isVisible { panel.orderFrontRegardless() } // never makeKey, never activate
        // SwiftUI may lay out the new phase on the next turn; size and centre again then.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                self.place(panel)
            }
        }
    }

    private func place(_ panel: NSPanel) {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        guard let visible = BubblePlacement.visibleFrame(containing: mouse, screens: screens) else { return }
        let origin = BubblePlacement.origin(size: size, visibleFrame: visible)
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func makePanel() -> RecordingBubblePanel {
        let panel = RecordingBubblePanel()
        let host = FirstMouseHostingView(rootView: RecordingBubbleView(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        return panel
    }
}

/// The bubble (DICT-13): red dot, live wave and close while listening (time in toggle mode),
/// spinner and "Typing…" after the stop, a message for a few seconds after a failure.
struct RecordingBubbleView: View {
    @ObservedObject var model: RecordingBubbleModel

    var body: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .hidden:
                EmptyView()
            case .listening(let showsTime):
                Circle().fill(Color.red).frame(width: 8, height: 8)
                WaveBars(levels: model.wave.levels)
                if showsTime {
                    Text(model.elapsed)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                closeButton(help: "Stop and type")
            case .typing:
                ProgressView().controlSize(.small).tint(.white)
                Text("Typing…").font(.system(size: 13)).foregroundStyle(.white)
                Spacer(minLength: 0)
            case .message(let text):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.yellow)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360, alignment: .leading)
                closeButton(help: "Hide")
            }
        }
        .padding(.horizontal, 14)
        .frame(minWidth: model.phase == .typing ? 200 : nil, minHeight: 40)
        .background(Capsule().fill(Color.black.opacity(0.88)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .padding(6) // room for the panel shadow
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }

    private func closeButton(help: String) -> some View {
        Button(action: model.onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.white.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Vertical bars for the wave, newest on the right.
private struct WaveBars: View {
    let levels: [Float]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.white)
                    .frame(width: 2.5, height: 3 + CGFloat(levels[i]) * 19)
            }
        }
        .frame(height: 22)
        .animation(.linear(duration: 1 / RecordingBubble.sampleHz), value: levels)
        .accessibilityHidden(true)
    }
}
