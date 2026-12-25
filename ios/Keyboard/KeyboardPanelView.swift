import CallScribeKit
import SwiftUI
import UIKit

/// The compact panel (IOS-09, mockups/keyboard-compact.html): a top line (session or recording
/// time, status) and one row: History or ✕, the 60 pt mic between two live waves, delete or ✓,
/// return. 94 pt tall above the system's globe and mic strip.
struct KeyboardPanelView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .frame(height: Metrics.topHeight)
                .padding(.horizontal, Metrics.textInset)
                .padding(.top, Metrics.topInset)
            row
                .frame(height: Metrics.rowHeight)
                .padding(.horizontal, Metrics.sideInset)
                .padding(.top, Metrics.rowGap)
            Spacer(minLength: 0)
        }
        .coordinateSpace(name: "kb.panel")
        .onPreferenceChange(ProofFrames.self) { model.proofFrames = $0 }
        .accessibilityIdentifier("kb.panel")
    }

    enum Metrics {
        static let height: CGFloat = 94
        static let topInset: CGFloat = 12
        static let topHeight: CGFloat = 16
        static let rowGap: CGFloat = 6
        static let rowHeight: CGFloat = 60
        static let sideInset: CGFloat = 8
        static let textInset: CGFloat = 14
        static let gap: CGFloat = 8
        static let keyHeight: CGFloat = 44
        static let smallKey: CGFloat = 52
        static let returnKey: CGFloat = 64
    }

    // MARK: Top line

    private var topBar: some View {
        HStack(spacing: 8) {
            if model.panel.isRecording {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("● " + Self.elapsed(since: model.recordingSince, now: context.date))
                        .foregroundStyle(Palette.red)
                        .monospacedDigit()
                }
                .accessibilityIdentifier("kb.session")
                .proofFrame("kb.session")
            } else {
                Text(model.sessionLabel)
                    .foregroundStyle(Palette.label)
                    .accessibilityIdentifier("kb.session")
                    .proofFrame("kb.session")
            }
            Spacer(minLength: 8)
            Text(model.panel.status)
                .foregroundStyle(Palette.label)
                .truncationMode(.tail)
                .accessibilityIdentifier("kb.title")
                .proofFrame("kb.title")
        }
        .font(.system(size: 13))
        .lineLimit(1)
    }

    static func elapsed(since start: Date?, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start ?? now)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Row

    private var row: some View {
        let recording = model.panel.isRecording
        return HStack(spacing: Metrics.gap) {
            if model.showsGlobe {
                GlobeKey(model: model)
                    .frame(width: Metrics.smallKey, height: Metrics.keyHeight)
                    .background(KeyFace())
                    .proofFrame("kb.globe")
            }
            if recording {
                key(id: "kb.cancel", label: "Cancel", width: Metrics.smallKey, action: model.cancel) {
                    Image(systemName: "xmark").font(.system(size: 18, weight: .medium))
                }
            } else {
                key(id: "kb.history", label: "History", width: Metrics.smallKey,
                    selected: model.showsHistory, action: { model.showsHistory.toggle() }) {
                    Image(systemName: "clock").font(.system(size: 18))
                }
            }
            Group {
                if model.showsHistory && !recording { historyStrip } else { micCentre }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if recording {
                key(id: "kb.done", label: "Type it", width: Metrics.smallKey, fill: Palette.blue, action: model.done) {
                    Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                }
            } else {
                RepeatKey(action: model.deleteBackward) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 16))
                        .frame(width: Metrics.smallKey, height: Metrics.keyHeight)
                        .background(KeyFace())
                }
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("kb.delete")
                .proofFrame("kb.delete")
            }
            key(id: "kb.return", label: model.returnTitle, width: Metrics.returnKey, action: model.newline) {
                Text(model.returnTitle).font(.system(size: 16)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .foregroundStyle(Palette.keyText)
    }

    private func key<L: View>(id: String, label: String, width: CGFloat, fill: Color? = nil, selected: Bool = false,
                              action: @escaping () -> Void, @ViewBuilder content: () -> L) -> some View {
        Button(action: action) {
            content()
                .frame(width: width, height: Metrics.keyHeight)
                .background(KeyFace(fill: fill ?? (selected ? Palette.selectedKey : nil)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .proofFrame(id)
    }

    private var micCentre: some View {
        let recording = model.panel.isRecording
        return HStack(spacing: 12) {
            WaveView(levels: model.levels, live: recording, newestAtEnd: true)
                .frame(height: recording ? 28 : 24)
                .accessibilityIdentifier("kb.waveL")
                .proofFrame("kb.waveL")
            MicKey(model: model)
            WaveView(levels: model.levels, live: recording, newestAtEnd: false)
                .frame(height: recording ? 28 : 24)
                .accessibilityIdentifier("kb.waveR")
                .proofFrame("kb.waveR")
        }
    }

    // MARK: History (in place of the mic and waves)

    private var historyStrip: some View {
        Group {
            if model.recent.isEmpty {
                Text(model.fullAccess ? "No dictations yet" : "Allow Full Access to see History")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.label)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.recent) { entry in
                            Button { model.insert(entry) } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Self.meta(entry))
                                        .font(.system(size: 10))
                                        .foregroundStyle(Palette.label)
                                    Text(entry.text)
                                        .font(.system(size: 14))
                                        .foregroundStyle(Palette.keyText)
                                }
                                .lineLimit(1)
                                .frame(maxWidth: 170, alignment: .leading)
                                .padding(.horizontal, 8)
                                .frame(height: Metrics.keyHeight)
                                .background(KeyFace())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Inserts this text")
                            .proofFrame("kb.historyEntry\(model.recent.firstIndex(of: entry) ?? 0)")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .accessibilityIdentifier("kb.historyStrip")
        .proofFrame("kb.historyStrip")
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
}

/// The mock's colours (light), with dark-mode pairs.
enum Palette {
    static let blue = Color(red: 10 / 255, green: 132 / 255, blue: 1)
    static let red = Color(red: 1, green: 59 / 255, blue: 48 / 255)
    static let label = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.70, alpha: 1) : UIColor(white: 0x55 / 255, alpha: 1) })
    static let keyText = Color(UIColor { $0.userInterfaceStyle == .dark ? .white : UIColor(white: 0x11 / 255, alpha: 1) })
    static let key = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white })
    static let selectedKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.30, alpha: 1) : UIColor(white: 0.80, alpha: 1) })
    static let keyShadow = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0, alpha: 0.5) : UIColor(white: 0x88 / 255, alpha: 1) })
    static let idleWave = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.45, alpha: 1) : UIColor(white: 0xaa / 255, alpha: 1) })
}

/// A key: white, 8 pt corners, a 1 pt shadow below (mock .k).
struct KeyFace: View {
    var fill: Color?
    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(fill ?? Palette.key)
            .shadow(color: Palette.keyShadow, radius: 0, x: 0, y: 1)
    }
}

/// The 60 pt mic key. Finger down starts; a short tap leaves it open, a hold types on release.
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
                .fill(recording || busy ? Palette.red : (disabled || model.panel.phase == .noSession ? Color(.systemGray) : Palette.blue))
                .scaleEffect(pressing ? 0.94 : 1)
            if busy {
                ProgressView().tint(.white)
            } else if recording {
                RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 16, height: 16)
            } else {
                Image(systemName: "mic.fill").font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
            }
        }
        .frame(width: 60, height: 60)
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
        .proofFrame("kb.mic")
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

/// One of the two waves beside the mic: 9 bars, 3 pt wide and 3 pt apart. Live: the newest level
/// sits next to the mic. Idle: the mock's resting shape in grey.
struct WaveView: View {
    var levels: [Float]
    var live: Bool
    /// true for the left wave (newest on its right, next to the mic).
    var newestAtEnd: Bool
    static let count = 9
    static let resting: [CGFloat] = [4, 20, 7, 8, 6, 13, 15, 15, 18]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 3) {
                ForEach(Array(heights(max: geo.size.height).enumerated()), id: \.offset) { _, h in
                    Capsule()
                        .fill(live ? Palette.blue : Palette.idleWave)
                        .frame(width: 3, height: h)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(width: CGFloat(Self.count) * 3 + CGFloat(Self.count - 1) * 3)
        .animation(.linear(duration: 0.05), value: levels)
        .accessibilityHidden(true)
    }

    private func heights(max top: CGFloat) -> [CGFloat] {
        guard live else { return Self.resting }
        let shown = Array(levels.suffix(Self.count))
        let padded = Array(repeating: Float(0), count: Swift.max(0, Self.count - shown.count)) + shown
        let bars = padded.map { 3 + CGFloat(Swift.min(1, Swift.max(0, $0))) * (top - 3) }
        return newestAtEnd ? bars : bars.reversed()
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

/// Debug proof (IOS-09 pixel proof): every named element's frame in the panel, written by the
/// model to the path the app's -proofKeyboardOut flag stored (XCUITest cannot see inside a
/// keyboard extension). Release builds record nothing.
struct ProofFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func proofFrame(_ id: String) -> some View {
        #if DEBUG
        return background(GeometryReader { geo in
            Color.clear.preference(key: ProofFrames.self, value: [id: geo.frame(in: .named("kb.panel"))])
        })
        #else
        return self
        #endif
    }
}
