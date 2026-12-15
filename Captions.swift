import SwiftUI

/// One subtitle entry in the SRT.
struct CaptionCue: Identifiable, Equatable {
    let id = UUID()
    var start: Double   // seconds from when captioning started
    var end: Double
    var text: String
    /// Start time of each word, when known from the speech engine (used to split captions).
    var wordStarts: [Double] = []
}

/// A word (or word fragment) with its timing from the speech engine.
struct TimedWord {
    let text: String
    let start: Double?
    let end: Double?
}

enum KeyBackground: String, CaseIterable, Identifiable {
    case green = "Green (chroma key)"
    case blue = "Blue (chroma key)"
    case magenta = "Magenta (chroma key)"
    case black = "Black (luma key)"

    var id: String { rawValue }
    var color: Color {
        switch self {
        case .green: return Color(red: 0, green: 1, blue: 0)
        case .blue: return Color(red: 0, green: 0, blue: 1)
        case .magenta: return Color(red: 1, green: 0, blue: 1)
        case .black: return .black
        }
    }
}

struct CaptionStyle {
    var fontSize: Double = 35          // at 720p; scales with output window height
    var textColor: Color = .white
    var boxColor: Color = .black
    var boxOpacity: Double = 0.75
    var key: KeyBackground = .green
    var lineCount = 2
    var charsPerLine = 60
    var bottomMargin: Double = 0.07    // fraction of output height
    var boxWidth: Double = 0.8         // fixed box width, fraction of output width
    var clearAfterSeconds: Double = 6  // blank the lower third after this much silence
    var maxCharsPerCue = 120           // SRT cue length (two 60-char lines)
}

enum CueBuilder {
    /// Splits one finalized phrase into readable SRT cues, using word timings when available.
    static func cues(from words: [TimedWord], fallbackStart: Double, fallbackEnd: Double, maxChars: Int,
                     maxLines: Int = 2) -> [CaptionCue] {
        var result: [CaptionCue] = []
        var buffer: [TimedWord] = []
        let width = max(10, maxChars / 2)
        /// True if the text wraps to no more than `maxLines` lines.
        func fits(_ text: String) -> Bool { lines(text, width: width).count <= maxLines }
        func flat(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: " ") }

        func flush() {
            let text = buffer.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            defer { buffer.removeAll() }
            guard !text.isEmpty else { return }
            let start = buffer.compactMap(\.start).first ?? result.last?.end ?? fallbackStart
            let end = buffer.compactMap(\.end).last ?? fallbackEnd
            var cue = CaptionCue(start: start, end: max(end, start + 0.8), text: wrap(text, width: maxChars / 2))
            cue.wordStarts = wordStartTimes(buffer, fallback: start)
            result.append(cue)
        }

        for word in words {
            let current = buffer.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            let candidate = (current + word.text).trimmingCharacters(in: .whitespaces)
            if !current.isEmpty && (candidate.count > maxChars || !fits(candidate)) { flush() }
            buffer.append(word)
            // Prefer breaking at sentence ends once the cue has some substance.
            let joined = buffer.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            if let last = joined.last, ".?!".contains(last), joined.count > maxChars / 3 { flush() }
        }
        flush()

        // Never let a cue be a single word. Join it to the cue before (or after, if it's first) when
        // that still fits in the line limit; otherwise borrow a word from that cue instead.
        var i = 0
        while i < result.count && result.count > 1 {
            let plain = flat(result[i].text)
            guard !plain.contains(" ") else { i += 1; continue }
            if i > 0 {
                let prev = flat(result[i - 1].text)
                if fits(prev + " " + plain) {
                    result[i - 1].text = wrap(prev + " " + plain, width: width)
                    result[i - 1].end = result[i].end
                    result[i - 1].wordStarts += result[i].wordStarts
                    result.remove(at: i)
                    continue
                }
                var prevWords = prev.split(separator: " ").map(String.init)
                if prevWords.count >= 3 {
                    let moved = prevWords.removeLast()
                    let aligned = result[i - 1].wordStarts.count == prevWords.count + 1
                    result[i - 1].text = wrap(prevWords.joined(separator: " "), width: width)
                    result[i].text = wrap(moved + " " + plain, width: width)
                    if aligned, let t = result[i - 1].wordStarts.last {
                        result[i - 1].wordStarts.removeLast()
                        result[i - 1].end = t
                        result[i].start = t
                        result[i].wordStarts = [t] + result[i].wordStarts
                    } else {
                        result[i - 1].wordStarts = []
                        result[i].wordStarts = []
                    }
                }
                i += 1
            } else {
                let next = flat(result[1].text)
                if fits(plain + " " + next) {
                    result[1].text = wrap(plain + " " + next, width: width)
                    result[1].start = result[0].start
                    result[1].wordStarts = result[0].wordStarts + result[1].wordStarts
                    result.remove(at: 0)
                    continue
                }
                var nextWords = next.split(separator: " ").map(String.init)
                if nextWords.count >= 3 {
                    let moved = nextWords.removeFirst()
                    let aligned = result[1].wordStarts.count == nextWords.count + 1
                    result[0].text = wrap(plain + " " + moved, width: width)
                    result[1].text = wrap(nextWords.joined(separator: " "), width: width)
                    if aligned {
                        result[0].wordStarts.append(result[1].wordStarts.removeFirst())
                        if let t = result[1].wordStarts.first {
                            result[0].end = t
                            result[1].start = t
                        }
                    } else {
                        result[0].wordStarts = []
                        result[1].wordStarts = []
                    }
                }
                i += 1
            }
        }

        // Keep cues from overlapping.
        for i in result.indices.dropLast() where result[i].end > result[i + 1].start {
            result[i].end = result[i + 1].start
        }
        return result
    }

    /// The start time of each whitespace-separated word in a run of timed pieces.
    static func wordStartTimes(_ pieces: [TimedWord], fallback: Double) -> [Double] {
        var runStarts: [(offset: Int, time: Double?)] = []
        var position = 0
        for piece in pieces {
            runStarts.append((position, piece.start))
            position += piece.text.count
        }
        let joined = pieces.map(\.text).joined()
        var times: [Double] = []
        var inWord = false
        var last = fallback
        for (offset, character) in joined.enumerated() {
            if character.isWhitespace { inWord = false; continue }
            if !inWord {
                inWord = true
                if let t = runStarts.last(where: { $0.offset <= offset })?.time { last = t }
                times.append(last)
            }
        }
        return times
    }

    /// Word-wraps text into lines no longer than `width` characters (joined by newlines).
    static func wrap(_ text: String, width: Int) -> String {
        lines(text, width: width).joined(separator: "\n")
    }

    static func lines(_ text: String, width: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ") {
            if line.isEmpty {
                line = String(word)
            } else if line.count + 1 + word.count <= width {
                line += " " + word
            } else {
                lines.append(line)
                line = String(word)
            }
        }
        if !line.isEmpty { lines.append(line) }
        // Never leave a single word alone on the last line; keep it with the line above.
        if lines.count > 1, let last = lines.last, !last.contains(" ") {
            lines.removeLast()
            lines[lines.count - 1] += " " + last
        }
        return lines
    }
}

enum SRT {
    static func timestamp(_ seconds: Double) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    static func render(_ cues: [CaptionCue]) -> String {
        withoutOverlaps(cues).enumerated().map { index, cue in
            "\(index + 1)\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n"
        }
        .joined(separator: "\n")
    }

    /// Sorts captions by start time and ends each one no later than the next begins.
    /// Editors such as Premiere merge or drop captions that overlap on one track.
    static func withoutOverlaps(_ cues: [CaptionCue]) -> [CaptionCue] {
        var sorted = cues.sorted { $0.start < $1.start }
        for i in sorted.indices.dropLast() where sorted[i].end > sorted[i + 1].start {
            sorted[i].end = max(sorted[i].start + 0.04, sorted[i + 1].start)
        }
        return sorted
    }

    /// Reads SRT text (tolerates CRLF, a byte-order mark, stray spaces, missing numbers and <i>-style tags).
    static func parse(_ raw: String) -> [CaptionCue] {
        let normalized = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")

        var cues: [CaptionCue] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n").map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timing].components(separatedBy: "-->")
            guard parts.count == 2, let start = parseTime(parts[0]), let end = parseTime(parts[1]) else { continue }
            let body = lines[(timing + 1)...]
                .joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            cues.append(CaptionCue(start: start, end: max(end, start), text: body))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// Accepts "01:02:03,450", "01:02:03.45", "02:03" or plain seconds like "123.5".
    static func parseTime(_ string: String) -> Double? {
        let token = string.trimmingCharacters(in: .whitespaces)
            .split(separator: " ").first.map(String.init) ?? ""
        let parts = token.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, !parts.contains(where: { $0 == nil }) else { return nil }
        let v = parts.compactMap { $0 }
        switch v.count {
        case 1: return v[0]
        case 2: return v[0] * 60 + v[1]
        case 3: return v[0] * 3600 + v[1] * 60 + v[2]
        default: return nil
        }
    }

    static func write(_ cues: [CaptionCue], to url: URL) throws {
        try render(cues).write(to: url, atomically: true, encoding: .utf8)
    }
}
