import Foundation
import AppKit
import UniformTypeIdentifiers

/// Plays an SRT file out to the caption output window, in time.
extension CaptionEngine {

    // MARK: Loading

    func chooseSRTToPlay() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { loadSRT(from: url) }
    }

    func loadSRT(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            status = "Couldn't read \(url.lastPathComponent)."
            return
        }
        let parsed = SRT.parse(text)
        guard !parsed.isEmpty else {
            status = "No captions found in \(url.lastPathComponent)."
            return
        }
        stopPlayback()
        playbackCues = parsed
        playbackFileName = url.lastPathComponent
        status = "Loaded \(parsed.count) captions from \(url.lastPathComponent)"
    }

    func loadCurrentSessionForPlayback() {
        guard !cues.isEmpty else { return }
        stopPlayback()
        playbackCues = cues
        playbackFileName = "This session's captions"
        status = "Loaded \(cues.count) captions from this session"
    }

    // MARK: Transport

    func play() {
        guard !isRunning else { status = "Stop live captioning before playing an SRT."; return }
        guard !playbackCues.isEmpty else { status = "Load an SRT file to play first."; return }
        if playbackPosition >= playbackDuration { playbackPosition = 0 }
        playbackAnchor = Date().addingTimeInterval(-playbackPosition)
        isPlaying = true
        status = "Playing \(playbackFileName ?? "SRT")"
        playbackTask?.cancel()
        playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tickPlayback()
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    func pause() {
        guard isPlaying else { return }
        playbackTask?.cancel()
        playbackTask = nil
        playbackPosition = min(Date().timeIntervalSince(playbackAnchor), playbackDuration)
        isPlaying = false
        status = "Paused at \(SRT.timestamp(playbackPosition).prefix(8))"
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        let wasActive = isPlaying || playbackPosition > 0
        isPlaying = false
        playbackPosition = 0
        if wasActive {
            displayLines = []
            status = "Playback stopped"
        }
    }

    func restartPlayback() {
        seek(to: 0)
        play()
    }

    func seek(to time: Double) {
        guard !playbackCues.isEmpty else { return }
        playbackPosition = max(0, min(time, playbackDuration))
        if isPlaying { playbackAnchor = Date().addingTimeInterval(-playbackPosition) }
        showCue(at: playbackPosition)
    }

    func nudge(_ seconds: Double) { seek(to: currentPlaybackTime + seconds) }

    func nextCue() {
        let now = currentPlaybackTime
        if let cue = playbackCues.first(where: { $0.start > now + 0.05 }) { seek(to: cue.start) }
    }

    func previousCue() {
        let now = currentPlaybackTime
        guard let index = playbackCues.lastIndex(where: { $0.start <= now + 0.05 }) else { seek(to: 0); return }
        // If we're well into a caption, jump to its start; otherwise go to the one before.
        if now - playbackCues[index].start > 1 || index == 0 {
            seek(to: playbackCues[index].start)
        } else {
            seek(to: playbackCues[index - 1].start)
        }
    }

    var currentPlaybackTime: Double {
        isPlaying ? Date().timeIntervalSince(playbackAnchor) : playbackPosition
    }

    var currentPlaybackCueIndex: Int? {
        let t = currentPlaybackTime
        return playbackCues.firstIndex { $0.start <= t && t < $0.end }
    }

    // MARK: Internals

    func tickPlayback() {
        let t = Date().timeIntervalSince(playbackAnchor)
        if t >= playbackDuration {
            playbackTask?.cancel()
            playbackTask = nil
            isPlaying = false
            playbackPosition = playbackDuration
            displayLines = []
            status = "Playback finished"
            return
        }
        playbackPosition = t
        showCue(at: t)
    }

    func showCue(at time: Double) {
        var lines: [String] = []
        if let cue = playbackCues.first(where: { $0.start <= time && time < $0.end }) {
            // Keep the line breaks exactly as written in the SRT.
            lines = cue.text.split(separator: "\n").map(String.init)
        }
        if lines != displayLines { displayLines = lines }
    }
}
