import CallScribeKit
import SwiftUI

/// The voice wave: one bar per level, newest on the right. Mocked shape (notetaker-and-models.html .wave,
/// iphone-device-size.html rec.wave): thin round-ended bars, 3 pt apart, the width shared out, 6 to 28 pt high
/// in a 32 pt row.
struct WaveView: View {
    let levels: [Float]
    var color: Color = .primary
    var gap: CGFloat = 3
    var minBar: CGFloat = 6
    var maxBar: CGFloat = 28

    var body: some View {
        GeometryReader { geo in
            let count = max(1, levels.count)
            let width = max(1, (geo.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            let top = min(maxBar, geo.size.height)
            let low = min(minBar, top)
            HStack(alignment: .center, spacing: gap) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    RoundedRectangle(cornerRadius: min(2, width / 2), style: .circular)
                        .fill(color)
                        .frame(width: width, height: low + (top - low) * CGFloat(min(1, max(0, level))))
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
            if compact { banner(recording) } else { card(recording) }
        }
    }

    /// The approved frame (notetaker-and-models.html): the caption line, then dot, wave, time and stop on one
    /// row, in a card with a thin red border.
    private func card(_ recording: NoteRecorder.Recording) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recording · on this phone")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 13) {
                Circle().fill(.red).frame(width: 12, height: 12)
                    .shadow(color: .red, radius: 4)
                    .accessibilityElement().accessibilityLabel("Recording dot").accessibilityIdentifier("rec.dot")
                WaveView(levels: recorder.levels)
                    .frame(height: 32)
                    .overlay(Color.clear.accessibilityElement().accessibilityLabel("Voice level").accessibilityIdentifier("rec.wave"))
                TimelineView(.periodic(from: recording.startedAt, by: 1)) { context in
                    Text(NoteStore.timerText(context.date.timeIntervalSince(recording.startedAt)))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Recording time")
                        .accessibilityIdentifier("rec.time")
                }
                Button {
                    recorder.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Color.red, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop recording")
                .accessibilityIdentifier("rec.stop")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.red.opacity(0.33), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rec.card")
    }

    /// The smaller card above the tab bar on the other tabs (not in the mockups).
    private func banner(_ recording: NoteRecorder.Recording) -> some View {
        Group {
            HStack(spacing: 12) {
                Circle().fill(.red).frame(width: 10, height: 10)
                    .accessibilityElement().accessibilityLabel("Recording dot").accessibilityIdentifier("rec.dot")
                VStack(alignment: .leading, spacing: 4) {
                    Text(compact ? "Recording a note" : "Recording · on this phone")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    WaveView(levels: compact ? Array(recorder.levels.suffix(16)) : recorder.levels, gap: 2, minBar: 3)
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
