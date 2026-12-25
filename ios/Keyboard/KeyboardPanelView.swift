import CallScribeKit
import SwiftUI
import UIKit

/// The panel (approved mockup, middle phone): top bar (History, state, session time), big mic
/// (tap or hold) with ✕ and ✓ while listening, live wave, bottom row globe / space / ⌫ / return.
struct KeyboardPanelView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 14)
                .padding(.top, 10)
            Group {
                if model.showsHistory { historyStrip } else { micArea }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomRow
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Button {
                model.showsHistory.toggle()
            } label: {
                Label("History", systemImage: "clock")
                    .labelStyle(.titleAndIcon)
            }
            .disabled(model.panel.isRecording)
            .accessibilityIdentifier("kb.history")
            Spacer()
            Text(model.panel.title)
                .foregroundStyle(model.panel.isRecording ? Color.red : .secondary)
                .accessibilityIdentifier("kb.title")
            Spacer()
            Text(model.sessionLabel)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("kb.session")
        }
        .font(.footnote)
        .tint(.secondary)
        .lineLimit(1)
    }

    // MARK: Mic

    private var micArea: some View {
        VStack(spacing: 10) {
            HStack(spacing: 28) {
                sideButton("xmark", label: "Cancel", id: "kb.cancel") { model.cancel() }
                    .opacity(model.panel.isRecording ? 1 : 0)
                MicKey(model: model)
                sideButton("checkmark", label: "Type it", id: "kb.done") { model.done() }
                    .opacity(model.panel.isRecording ? 1 : 0)
            }
            WaveView(levels: model.levels, live: model.panel.isRecording)
                .frame(height: 30)
            Text(model.panel.isRecording ? " " : model.panel.hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 20)
                .accessibilityIdentifier("kb.hint")
        }
        .padding(.top, 6)
    }

    private func sideButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 48, height: 48)
                .background(Circle().fill(Color(.secondarySystemFill)))
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .disabled(!model.panel.isRecording)
    }

    // MARK: History strip

    private var historyStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.recent.isEmpty {
                Text(model.fullAccess ? "No dictations yet" : "Allow Full Access to see History")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(model.recent) { entry in
                    Button { model.insert(entry) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.meta(entry))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(entry.text)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemFill)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Inserts this text")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    static func meta(_ entry: DictationEntry) -> String {
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        let outcome: String
        switch entry.outcome {
        case .typed: outcome = "typed"
        case .copiedOnly: outcome = "copied, not typed"
        case .failed: outcome = "could not type"
        case .nothingHeard: outcome = "nothing heard"
        }
        return [time, entry.appName, outcome].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Bottom row

    private var bottomRow: some View {
        HStack(spacing: 6) {
            if model.showsGlobe {
                GlobeKey(model: model)
                    .frame(width: 46, height: 42)
                    .background(keyBackground)
            }
            Button { model.space() } label: {
                Text("space").frame(maxWidth: .infinity, minHeight: 42)
            }
            .background(keyBackground)
            RepeatKey(action: model.deleteBackward) {
                Image(systemName: "delete.left").frame(width: 52, height: 42)
            }
            .background(keyBackground)
            .accessibilityLabel("Delete")
            Button { model.newline() } label: {
                Text(model.returnTitle).frame(width: 84, height: 42)
            }
            .background(keyBackground)
        }
        .font(.body)
        .foregroundStyle(.primary)
    }

    private var keyBackground: some View {
        RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill))
    }
}

/// The big mic key. Finger down starts; a short tap leaves it open, a hold types on release.
struct MicKey: View {
    @ObservedObject var model: KeyboardModel
    @State private var pressing = false

    var body: some View {
        let recording = model.panel.isRecording
        let busy = model.panel.recordingSeq != nil && !recording
        let disabled: Bool = {
            switch model.panel.phase {
            case .needsFullAccess, .notetakerRecording: return true
            default: return false
            }
        }()
        ZStack {
            Circle()
                .fill(recording ? Color.red.opacity(0.25) : .clear)
                .frame(width: 120, height: 120)
            Circle()
                .fill(recording || busy ? Color.red : (disabled || model.panel.phase == .noSession ? Color(.systemGray) : Color.accentColor))
                .frame(width: 96, height: 96)
                .scaleEffect(pressing ? 0.94 : 1)
            if busy {
                ProgressView().tint(.white).controlSize(.large)
            } else if recording {
                RoundedRectangle(cornerRadius: 5).fill(.white).frame(width: 30, height: 30)
            } else {
                Image(systemName: "mic.fill").font(.system(size: 38, weight: .medium)).foregroundStyle(.white)
            }
        }
        .frame(width: 120, height: 120)
        .opacity(disabled ? 0.5 : 1)
        .overlay(
            TouchArea(
                down: { pressing = true; model.micDown() },
                up: { pressing = false; model.micUp() }
            )
            .clipShape(Circle())
        )
        .accessibilityElement()
        .accessibilityLabel(recording ? "Stop and type" : "Dictate")
        .accessibilityIdentifier("kb.mic")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.micDown(); model.micUp() }
    }
}

/// Raw touch down and up (UIKit control events): a SwiftUI drag gesture can miss the end of a
/// quick tap in a keyboard while the panel redraws. Up includes a cancelled touch.
struct TouchArea: UIViewRepresentable {
    let down: () -> Void
    let up: () -> Void

    func makeUIView(context: Context) -> UIControl {
        let control = UIControl()
        control.backgroundColor = .clear
        control.addTarget(context.coordinator, action: #selector(Coordinator.down(_:)), for: .touchDown)
        control.addTarget(context.coordinator, action: #selector(Coordinator.up(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return control
    }

    func updateUIView(_ uiView: UIControl, context: Context) {
        context.coordinator.onDown = down
        context.coordinator.onUp = up
    }

    func makeCoordinator() -> Coordinator { Coordinator(onDown: down, onUp: up) }

    final class Coordinator: NSObject {
        var onDown: () -> Void
        var onUp: () -> Void
        private var isDown = false
        init(onDown: @escaping () -> Void, onUp: @escaping () -> Void) {
            self.onDown = onDown
            self.onUp = onUp
        }

        @objc func down(_ sender: UIControl) {
            guard !isDown else { return }
            isDown = true
            onDown()
        }

        @objc func up(_ sender: UIControl) {
            guard isDown else { return }
            isDown = false
            onUp()
        }
    }
}

/// Live voice wave: one bar per level, newest on the right.
struct WaveView: View {
    var levels: [Float]
    var live: Bool
    private let count = 28

    var body: some View {
        let shown = Array(levels.suffix(count))
        let padded = Array(repeating: Float(0), count: max(0, count - shown.count)) + shown
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(padded.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(live ? Color.primary : Color.secondary.opacity(0.4))
                    .frame(width: 3, height: 3 + CGFloat(min(1, max(0, level))) * 26)
            }
        }
        .animation(.linear(duration: 0.05), value: levels)
        .accessibilityHidden(true)
    }
}

/// The system's next-keyboard key: tap switches, hold shows the list (UIKit does the work).
struct GlobeKey: UIViewRepresentable {
    let model: KeyboardModel

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "Next keyboard"
        button.accessibilityIdentifier = "kb.globe"
        button.addTarget(context.coordinator, action: #selector(Coordinator.handle(_:event:)), for: .allTouchEvents)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject {
        let model: KeyboardModel
        init(model: KeyboardModel) { self.model = model }

        @MainActor @objc func handle(_ sender: UIButton, event: UIEvent) {
            model.handleInputModeList(from: sender, with: event)
        }
    }
}

/// A key that repeats while held (delete).
struct RepeatKey<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var timer: Timer?

    var body: some View {
        label()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard timer == nil else { return }
                        action()
                        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { _ in
                            MainActor.assumeIsolated {
                                timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
                                    MainActor.assumeIsolated { action() }
                                }
                            }
                        }
                    }
                    .onEnded { _ in
                        timer?.invalidate()
                        timer = nil
                    }
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}
