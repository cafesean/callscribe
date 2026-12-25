import CallScribeKit
import SwiftUI

/// The voice wave: one bar per level, newest on the right.
struct WaveView: View {
    let levels: [Float]
    var color: Color = .primary

    var body: some View {
        GeometryReader { geo in
            let count = max(1, levels.count)
            let gap: CGFloat = 2
            let width = max(1.5, (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .center, spacing: gap) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(color)
                        .frame(width: width, height: max(3, geo.size.height * CGFloat(level)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
            .animation(.linear(duration: 0.1), value: levels)
        }
        .accessibilityHidden(true)
    }
}

/// The recording card (IOS-07): wave, timer, stop. Shown at the top of the Notetaker and, smaller,
/// above the tab bar on every other tab, so it is always in sight while a note records.
struct RecordingCard: View {
    @ObservedObject var recorder = NoteRecorder.shared
    var compact = false
    var onOpen: (() -> Void)?

    var body: some View {
        if let recording = recorder.recording {
            HStack(spacing: 12) {
                Circle().fill(.red).frame(width: 10, height: 10)
                    .accessibilityElement().accessibilityLabel("Recording dot").accessibilityIdentifier("rec.dot")
                VStack(alignment: .leading, spacing: 4) {
                    Text(compact ? "Recording a note" : "Recording · on this phone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    WaveView(levels: compact ? Array(recorder.levels.suffix(16)) : recorder.levels)
                        .frame(height: compact ? 16 : 28)
                        .overlay(Color.clear.accessibilityElement().accessibilityLabel("Voice level").accessibilityIdentifier("rec.wave"))
                }
                .contentShape(Rectangle())
                .onTapGesture { onOpen?() }
                TimelineView(.periodic(from: recording.startedAt, by: 1)) { context in
                    Text(NoteStore.timerText(context.date.timeIntervalSince(recording.startedAt)))
                        .font(.body.monospacedDigit())
                        .accessibilityLabel("Recording time")
                        .accessibilityIdentifier("rec.time")
                }
                Button {
                    recorder.stop()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: compact ? 30 : 36))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop recording")
                .accessibilityIdentifier("rec.stop")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, compact ? 8 : 12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.red.opacity(0.7), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(compact ? "rec.banner" : "rec.card")
        }
    }
}

/// Opens the Notetaker tab from a compact card.
struct OpenNotetakerKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var openNotetaker: (() -> Void)? {
        get { self[OpenNotetakerKey.self] }
        set { self[OpenNotetakerKey.self] = newValue }
    }
}

private struct RecordingBanner: ViewModifier {
    @ObservedObject var recorder = NoteRecorder.shared
    @Environment(\.openNotetaker) private var openNotetaker

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if recorder.isRecording {
                RecordingCard(compact: true, onOpen: openNotetaker)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

extension View {
    /// The compact recording card above the tab bar while a note records.
    func recordingBanner() -> some View { modifier(RecordingBanner()) }
}
