import AppKit
import CoreGraphics
import Foundation

/// Every item and every type on a pasteboard, copied into memory. A type whose data cannot be read
/// (promised data that never arrives) makes the snapshot incomplete, so it is never restored.
struct PasteboardSnapshot: Equatable {
    struct Entry: Equatable {
        var type: NSPasteboard.PasteboardType
        var data: Data
    }

    var items: [[Entry]]
    var complete: Bool

    static func take(_ pasteboard: NSPasteboard) -> PasteboardSnapshot {
        var complete = true
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type -> Entry? in
                guard let data = item.data(forType: type) else {
                    complete = false
                    return nil
                }
                return Entry(type: type, data: data)
            }
        }
        return PasteboardSnapshot(items: items, complete: complete)
    }

    /// Puts the saved items back, in their original order. Returns false when the write fails.
    @discardableResult
    func restore(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        let objects = items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: entry.type) }
            return item
        }
        return objects.isEmpty || pasteboard.writeObjects(objects)
    }
}

/// Puts dictated text into the app the user dictated into (DICT-04): guarded paste through the
/// pasteboard, then the user's clipboard is put back unless they copied something newer.
@MainActor
final class TextInserter: TextInserting {
    /// Hooks to the system, replaced by fakes in proofs so nothing is ever posted there.
    struct System {
        var frontmostPID: @MainActor () -> pid_t?
        /// True while any modifier key is physically held.
        var modifiersHeld: @MainActor () -> Bool
        /// Posts Cmd+V; false when the events could not be created.
        var postPaste: @MainActor () -> Bool

        static let live = System(
            frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            modifiersHeld: { TextInserter.modifiersHeldNow() },
            postPaste: { TextInserter.postCommandV() }
        )
    }

    /// The marker clipboard managers honour to skip an entry (nspasteboard.org).
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]
    static let keyV: CGKeyCode = 9

    let pasteboard: NSPasteboard
    var system: System
    /// Longest wait for the user to let go of every modifier before falling back to copy-only.
    var modifierWait: Double = 1.0
    /// Time the target app gets to read the pasteboard before the old contents go back.
    var restoreDelay: Double = 0.4
    /// Why the clipboard was left as it is after the last insertion, for the menu.
    private(set) var lastNote: String?

    private var tail: Task<Void, Never>?

    init(pasteboard: NSPasteboard = .general, system: System = .live) {
        self.pasteboard = pasteboard
        self.system = system
    }

    /// One insertion at a time: a second call waits for the first to finish (restore included).
    /// Cancelling the calling task before Cmd+V is posted restores the clipboard and pastes nothing.
    func insert(_ text: String, expectedPID: pid_t, canPost: Bool) async -> InsertOutcome {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await self.perform(text, expectedPID: expectedPID, canPost: canPost)
        }
        tail = Task { _ = await task.value }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func copy(_ text: String) {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(text, forType: .string)
    }

    private func perform(_ text: String, expectedPID: pid_t, canPost: Bool) async -> InsertOutcome {
        lastNote = nil
        guard canPost else {
            return copyOnly(text, "Typing is not allowed yet; the text is on the clipboard")
        }
        guard system.frontmostPID() == expectedPID else {
            return copyOnly(text, "You switched apps; the text is on the clipboard")
        }
        let deadline = Date().addingTimeInterval(modifierWait)
        while system.modifiersHeld() {
            if Date() >= deadline {
                return copyOnly(text, "A key was still held; the text is on the clipboard")
            }
            await pause(0.02)
        }
        if Task.isCancelled { return .failed("Canceled") }
        guard system.frontmostPID() == expectedPID else {
            return copyOnly(text, "You switched apps; the text is on the clipboard")
        }

        let snapshot = PasteboardSnapshot.take(pasteboard)
        guard let ours = writeTransient(text) else {
            putBack(snapshot, ifChangeCount: nil)
            return .failed("Could not write the clipboard")
        }
        if Task.isCancelled {
            putBack(snapshot, ifChangeCount: ours)
            return .failed("Canceled")
        }
        guard system.postPaste() else {
            putBack(snapshot, ifChangeCount: ours)
            return .failed("Could not send the paste keystroke")
        }
        // Not cancellable: the paste is already sent and the target needs time to read it.
        await pause(restoreDelay)
        putBack(snapshot, ifChangeCount: ours)
        return .pasted
    }

    private func copyOnly(_ text: String, _ reason: String) -> InsertOutcome {
        copy(text)
        return .copiedOnly(reason)
    }

    /// Writes the text as this-Mac-only plus the transient marker; returns the change count it made.
    private func writeTransient(_ text: String) -> Int? {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: Self.transientType)
        guard pasteboard.writeObjects([item]) else { return nil }
        return pasteboard.changeCount
    }

    /// Restores the snapshot only when the clipboard still holds our write and the snapshot is whole.
    private func putBack(_ snapshot: PasteboardSnapshot, ifChangeCount ours: Int?) {
        if let ours, pasteboard.changeCount != ours {
            lastNote = "Clipboard left as is: something new was copied"
        } else if !snapshot.complete {
            lastNote = "Clipboard left as is: an item on it could not be saved"
        } else if !snapshot.restore(to: pasteboard) {
            lastNote = "Clipboard could not be put back"
        }
    }

    /// Sleeps without reacting to task cancellation.
    private func pause(_ seconds: Double) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }

    static func modifiersHeldNow() -> Bool {
        !CGEventSource.flagsState(.hidSystemState).intersection(modifierMask).isEmpty
    }

    /// Cmd+V with flags set to Command only and our marker, so the shortcut watcher ignores it.
    /// Needs Accessibility; without it macOS drops the events (callers pass canPost false then).
    static func postCommandV() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        source.userData = SyntheticEvent.marker
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: SyntheticEvent.marker)
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
