import SwiftUI
import AppKit

// MARK: - Editing operations

extension CaptionEngine {
    private var wrapWidth: Int { max(10, style.maxCharsPerCue / 2) }

    static func plain(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func setText(_ plainText: String, for id: UUID) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        let wrapped = CueBuilder.wrap(Self.plain(plainText), width: wrapWidth)
        if cues[i].text != wrapped { cues[i].text = wrapped }
    }

    /// Splits a caption in two at the word break nearest the cursor (moving back to the start of
    /// a word if the cursor is inside one). Only this caption's timing changes.
    func splitCue(_ id: UUID, plainText: String, cursorUTF16: Int) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        let ns = plainText as NSString
        var cut = min(max(0, cursorUTF16), ns.length)
        // Move back to a word break.
        while cut > 0, cut < ns.length,
              let scalar = UnicodeScalar(ns.character(at: cut - 1)), !CharacterSet.whitespaces.contains(scalar) {
            cut -= 1
        }
        let before = Self.plain(ns.substring(to: cut))
        let after = Self.plain(ns.substring(from: cut))
        guard !before.isEmpty, !after.isEmpty else { return }

        let cue = cues[i]
        let wordsBefore = before.split(separator: " ").count
        let totalWords = wordsBefore + after.split(separator: " ").count
        var splitTime: Double
        if cue.wordStarts.count == totalWords {
            splitTime = cue.wordStarts[wordsBefore]                      // exact word timing
        } else {
            let fraction = Double(before.count) / Double(max(1, before.count + after.count))
            splitTime = cue.start + (cue.end - cue.start) * fraction      // words were edited: estimate
        }
        splitTime = min(max(splitTime, cue.start + 0.1), cue.end - 0.1)
        guard splitTime > cue.start, splitTime < cue.end else { return }

        var first = cue
        first.end = splitTime
        first.text = CueBuilder.wrap(before, width: wrapWidth)
        first.wordStarts = cue.wordStarts.count == totalWords ? Array(cue.wordStarts.prefix(wordsBefore)) : []

        var second = CaptionCue(start: splitTime, end: cue.end, text: CueBuilder.wrap(after, width: wrapWidth))
        second.wordStarts = cue.wordStarts.count == totalWords ? Array(cue.wordStarts.dropFirst(wordsBefore)) : []

        var updated = cues
        updated[i] = first
        updated.insert(second, at: i + 1)
        cues = updated
    }

    /// Joins a caption onto the one before it; the result spans both captions' times.
    func mergeWithPrevious(_ id: UUID, currentPlainText: String) {
        guard let i = cues.firstIndex(where: { $0.id == id }), i > 0 else { return }
        var previous = cues[i - 1]
        let current = cues[i]
        let joined = Self.plain(Self.plain(previous.text) + " " + Self.plain(currentPlainText))
        previous.text = CueBuilder.wrap(joined, width: wrapWidth)
        previous.end = max(previous.end, current.end)
        previous.wordStarts = previous.wordStarts + current.wordStarts
        var updated = cues
        updated[i - 1] = previous
        updated.remove(at: i)
        cues = updated
    }

    func setStart(_ seconds: Double, for id: UUID) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        cues[i].start = min(max(0, seconds), cues[i].end - 0.1)
        cues[i].wordStarts = []          // word timings no longer line up
    }

    func setEnd(_ seconds: Double, for id: UUID) {
        guard let i = cues.firstIndex(where: { $0.id == id }) else { return }
        cues[i].end = max(seconds, cues[i].start + 0.1)
    }
}

// MARK: - Views

/// One editable caption: start and end times, then its text.
/// Rows don't observe the engine, and only redraw when their own caption changes, so a long
/// list doesn't slow the app down as captions keep arriving.
struct CueRow: View, Equatable {
    let engine: CaptionEngine
    let cue: CaptionCue

    nonisolated static func == (lhs: CueRow, rhs: CueRow) -> Bool { lhs.cue == rhs.cue }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TimeField(seconds: cue.start) { engine.setStart($0, for: cue.id) }
                Text("→").foregroundStyle(.secondary)
                TimeField(seconds: cue.end) { engine.setEnd($0, for: cue.id) }
                Spacer()
            }
            CueTextField(
                text: CaptionEngine.plain(cue.text),
                onChange: { engine.setText($0, for: cue.id) },
                onSplit: { text, cursor in engine.splitCue(cue.id, plainText: text, cursorUTF16: cursor) },
                onMergeWithPrevious: { text in engine.mergeWithPrevious(cue.id, currentPlainText: text) })
        }
        .padding(.vertical, 2)
    }
}

/// A time like 00:01:23,450. Type a new value and press Return (or click away) to apply.
struct TimeField: View {
    let seconds: Double
    let onCommit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Time", text: $text, prompt: Text("00:00:00,000"))
            .labelsHidden()                       // the form would otherwise show the label above the box
            .multilineTextAlignment(.leading)
            .font(.caption.monospacedDigit())
            .textFieldStyle(.roundedBorder)
            .frame(width: 104)
            .focused($focused)
            .onAppear { text = SRT.timestamp(seconds) }
            .onChange(of: seconds) { _, new in if !focused { text = SRT.timestamp(new) } }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onSubmit(commit)
    }

    private func commit() {
        if let value = SRT.parseTime(text) { onCommit(value) }
        text = SRT.timestamp(seconds)
    }
}

/// Caption text box. Shift-Return splits the caption at the cursor;
/// Shift-Delete joins it onto the caption above.
struct CueTextField: NSViewRepresentable {
    let text: String
    let onChange: (String) -> Void
    let onSplit: (String, Int) -> Void
    let onMergeWithPrevious: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.lineBreakMode = .byWordWrapping
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.maximumNumberOfLines = 0
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.toolTip = "Shift-Return splits this caption at the cursor. Shift-Delete joins it to the caption above."
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? 360
        nsView.preferredMaxLayoutWidth = width
        let height = nsView.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 20
        return CGSize(width: width, height: max(20, height))
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CueTextField
        init(_ parent: CueTextField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            guard shift else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                let text = textView.string
                let cursor = textView.selectedRange().location
                control.window?.makeFirstResponder(nil)
                parent.onSplit(text, cursor)
                return true
            case #selector(NSResponder.deleteBackward(_:)),
                 #selector(NSResponder.deleteForward(_:)):
                let text = textView.string
                control.window?.makeFirstResponder(nil)
                parent.onMergeWithPrevious(text)
                return true
            default:
                return false
            }
        }
    }
}


/// The caption editor window.
struct CaptionListView: View {
    @EnvironmentObject var engine: CaptionEngine
    @State private var followNewest = true

    var body: some View {
        VStack(spacing: 0) {
            if engine.cues.isEmpty {
                Text("Captions appear here as they're finalized.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(engine.cues) { cue in
                        CueRow(engine: engine, cue: cue).equatable()
                            .id(cue.id)
                    }
                    .onChange(of: engine.cues.count) { _, _ in
                        if followNewest, let last = engine.cues.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            Divider()
            HStack {
                Toggle("Follow newest", isOn: $followNewest)
                    .help("Scroll to each new caption as it arrives. Turn off while editing older captions.")
                Spacer()
                Text("\(engine.cues.count) captions").foregroundStyle(.secondary)
                Button("Export SRT…") { engine.exportSRT() }
                    .disabled(engine.cues.isEmpty)
            }
            .padding(10)
        }
        .frame(minWidth: 420, minHeight: 300)
    }
}
