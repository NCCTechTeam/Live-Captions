import Foundation
import Speech
import AVFoundation
import CoreMedia
import AppKit

enum EngineError: LocalizedError {
    case unsupportedLanguage, noAudioFormat
    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage: return "That language isn't supported for live transcription on this Mac."
        case .noAudioFormat: return "The speech engine couldn't agree on an audio format."
        }
    }
}

@MainActor
final class CaptionEngine: ObservableObject {
    // Audio
    @Published var devices: [InputSource] = []
    @Published var selectedDeviceID: String? = UserDefaults.standard.string(forKey: "inputSource") {
        didSet {
            UserDefaults.standard.set(selectedDeviceID, forKey: "inputSource")
            if isChecking && oldValue != selectedDeviceID { restartCheck() }
        }
    }
    @Published var selectedChannel = UserDefaults.standard.object(forKey: "inputChannel") as? Int ?? -1 {  // -1 = mix all
        didSet {
            UserDefaults.standard.set(selectedChannel, forKey: "inputChannel")
            if isChecking && oldValue != selectedChannel { restartCheck() }
        }
    }
    @Published var gain: Double = 1 {
        didSet { capture.setGain(Float(gain)); deckCapture.setGain(Float(gain)); timeshiftCapture.setGain(Float(gain)) }
    }
    /// Input level lives in its own object so meter updates redraw only the meter, not the whole window.
    let levelMonitor = LevelMonitor()

    // Listening to the input on headphones
    private let monitorPlayer = MonitorPlayer()
    @Published var monitorOn = false {
        didSet { monitorPlayer.setEnabled(monitorOn) }
    }
    @Published var monitorVolume: Double = UserDefaults.standard.object(forKey: "monitorVolume") as? Double ?? 0.8 {
        didSet {
            monitorPlayer.setVolume(Float(monitorVolume))
            UserDefaults.standard.set(monitorVolume, forKey: "monitorVolume")
        }
    }

    // Speech
    @Published var languageID = "en-US"
    @Published var customVocabulary = ""                // one name/term per line

    // Output
    @Published var style = CaptionStyle()
    @Published var captionsHidden = false
    /// The lines on the caption output. Kept in their own object so only the output window
    /// redraws for every recognized word.
    let display = CaptionDisplay()
    var displayLines: [String] {
        get { display.lines }
        set { if display.lines != newValue { display.lines = newValue } }
    }

    // Session
    @Published var isRunning = false
    @Published var status = "Ready"
    @Published var cues: [CaptionCue] = [] { didSet { autosave() } }
    @Published var autosaveURL: URL?
    /// Time of day the current/last session's SRT 00:00:00 corresponds to.
    @Published var sessionStartedAt: Date?

    private var finalizedTail = ""
    private var volatileText = ""
    private var lastActivity = Date()

    private let capture = AudioCapture()
    private let deckCapture = DeckLinkAudioCapture()
    private let timeshiftCapture = TimeshiftAudioCapture()
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?

    // SRT playback (see Playback.swift)
    @Published var playbackCues: [CaptionCue] = []
    @Published var playbackFileName: String?
    @Published var playbackPosition: Double = 0
    @Published var isPlaying = false
    var playbackAnchor = Date()
    var playbackTask: Task<Void, Never>?
    var playbackDuration: Double { playbackCues.last?.end ?? 0 }

    // Network control for Bitfocus Companion etc. (see RemoteControl.swift)
    /// Default control port. 8766, not 8765, so it never collides with Timeshift Recorder on the same Mac.
    static let defaultRemotePort = 8766
    @Published var remotePort: Int = CaptionEngine.savedRemotePort()

    /// Earlier versions defaulted to 8765 (Timeshift Recorder's port) and saved it; move those to 8766 once.
    private static func savedRemotePort() -> Int {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "remotePort") as? Int
        if !defaults.bool(forKey: "remotePortMovedFrom8765") {
            defaults.set(true, forKey: "remotePortMovedFrom8765")
            if saved == nil || saved == 8765 {
                defaults.set(defaultRemotePort, forKey: "remotePort")
                return defaultRemotePort
            }
        }
        return saved ?? defaultRemotePort
    }
    @Published var remoteStatus = "Starting…"
    let remote = RemoteControl()

    static let languages: [(id: String, name: String)] = [
        ("en-US", "English (US)"), ("en-GB", "English (UK)"), ("en-AU", "English (Australia)"),
        ("en-CA", "English (Canada)"), ("es-US", "Spanish (US)"), ("es-MX", "Spanish (Mexico)"),
        ("es-ES", "Spanish (Spain)"), ("fr-FR", "French"), ("de-DE", "German"),
        ("it-IT", "Italian"), ("pt-BR", "Portuguese (Brazil)"), ("ja-JP", "Japanese"),
        ("ko-KR", "Korean"), ("zh-CN", "Chinese (Mandarin)")
    ]

    init() {
        capture.monitor = monitorPlayer
        deckCapture.monitor = monitorPlayer
        timeshiftCapture.monitor = monitorPlayer
        monitorPlayer.setVolume(Float(monitorVolume))
        refreshDevices()
        remote.engine = self
        restartRemote()
    }

    func restartRemote() {
        UserDefaults.standard.set(remotePort, forKey: "remotePort")
        remote.start(port: remotePort)
    }

    func refreshDevices() {
        devices = AudioDevices.allSources()
        if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
            let fallback = AudioDevices.defaultInputDeviceID().map { "ca:\($0)" }
            selectedDeviceID = devices.contains(where: { $0.id == fallback }) ? fallback : devices.first?.id
        }
    }

    var selectedDevice: InputSource? { devices.first { $0.id == selectedDeviceID } }

    // MARK: - Start / stop

    func start() async {
        guard !isRunning else { return }
        stopPlayback()
        if isChecking { stopCheck() }      // hand the input over to captioning
        do {
            let source = selectedDevice
            var usesDeckLink = false
            if case .deckLink = source?.kind { usesDeckLink = true }
            if case .timeshiftPlayer = source?.kind { usesDeckLink = true }   // no microphone access needed
            if !usesDeckLink {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    status = "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone."
                    return
                }
            }

            status = "Preparing speech model…"
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: languageID)) else {
                throw EngineError.unsupportedLanguage
            }
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.audioTimeRange])

            if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                status = "Downloading the speech model (first time only)…"
                try await install.downloadAndInstall()
            }

            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw EngineError.noAudioFormat
            }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let terms = customVocabulary
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if !terms.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = terms
                try await analyzer.setContext(context)
            }

            // New session: fresh cue list and a new autosave file.
            autosaveURL = nil
            cues = []
            finalizedTail = ""
            volatileText = ""
            displayLines = []

            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            inputContinuation = continuation
            self.analyzer = analyzer

            resultsTask = Task.detached { [weak self] in
                do {
                    for try await result in transcriber.results {
                        let arrived = Date()
                        await self?.handle(result, arrived: arrived)
                    }
                } catch {
                    await self?.transcriptionStopped(error.localizedDescription)
                }
            }

            try await analyzer.start(inputSequence: stream)

            // The SRT's 00:00:00 is the moment audio starts flowing to the speech engine.
            let startedAt = Date()
            sessionStartedAt = startedAt
            autosaveURL = Self.makeAutosaveURL(startedAt)

            let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void = { buffer in
                continuation.yield(AnalyzerInput(buffer: buffer))
            }
            let sourceName = source?.name ?? "input"
            try startCapture(source: source, onBuffer: onBuffer, format: format)

            isRunning = true
            lastActivity = Date()
            startClearTimer()
            if status.hasPrefix("Live — No video signal") == false {
                status = "Live — captioning \(sourceName)"
            }
        } catch {
            status = error.localizedDescription
            await teardown()
        }
    }

    // MARK: - Checking the input without captioning

    /// Meter and Listen run, the speech engine doesn't, and nothing is saved.
    @Published var isChecking = false

    func toggleCheck() {
        if isChecking { stopCheck() } else { Task { await startCheck() } }
    }

    func startCheck() async {
        guard !isRunning, !isChecking else { return }
        let source = selectedDevice
        if case .deckLink = source?.kind {} else if case .timeshiftPlayer = source?.kind {} else {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                status = "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone."
                return
            }
        }
        // The audio still needs a format to be converted to; nothing consumes it while checking.
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false) else { return }
        do {
            isChecking = true
            try startCapture(source: source, onBuffer: nil, format: format)
            if !status.hasPrefix("Checking — No video signal") {
                status = "Checking \(source?.name ?? "input") (not captioning)"
            }
        } catch {
            stopCaptures()
            isChecking = false
            status = error.localizedDescription
        }
    }

    func stopCheck() {
        guard isChecking else { return }
        stopCaptures()
        isChecking = false
        status = "Ready"
    }

    private func restartCheck() {
        stopCheck()
        Task { await startCheck() }
    }

    /// Opens the selected input and feeds the meter, Listen and (when captioning) the speech engine.
    private func startCapture(source: InputSource?, onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?,
                              format: AVAudioFormat) throws {
        let onLevel: @Sendable (Float) -> Void = { [weak self] rms in
            let db = 20 * log10(max(rms, 0.000_01))
            let normalized = max(0, min(1, (db + 60) / 60))
            Task { @MainActor in self?.levelMonitor.submit(normalized) }
        }
        let sourceName = source?.name ?? "input"
        switch source?.kind {
        case .deckLink(let identifier):
            deckCapture.onBuffer = onBuffer
            deckCapture.onLevel = onLevel
            deckCapture.onStatus = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.isRunning || self.isChecking else { return }
                    let prefix = self.isRunning ? "Live" : "Checking"
                    if message == "DeckLink signal restored" {
                        self.status = self.isRunning ? "Live — captioning \(sourceName)"
                                                     : "Checking \(sourceName) (not captioning)"
                    } else {
                        self.status = "\(prefix) — \(message)"
                    }
                }
            }
            try deckCapture.start(identifier: identifier, channels: source?.inputChannels ?? 16,
                                  channel: selectedChannel, gain: Float(gain), targetFormat: format)
        case .timeshiftPlayer:
            timeshiftCapture.onBuffer = onBuffer
            timeshiftCapture.onLevel = onLevel
            timeshiftCapture.onStatus = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.isRunning || self.isChecking else { return }
                    if message == "Connected to Timeshift Player" {
                        self.status = self.isRunning ? "Live — captioning \(sourceName)"
                                                     : "Checking \(sourceName) (not captioning)"
                    } else {
                        self.status = "\(self.isRunning ? "Live" : "Checking") — \(message)"
                    }
                }
            }
            try timeshiftCapture.start(channel: selectedChannel, gain: Float(gain), targetFormat: format)
        case .coreAudio(let deviceID):
            capture.onBuffer = onBuffer
            capture.onLevel = onLevel
            try capture.start(deviceID: deviceID, channel: selectedChannel,
                              gain: Float(gain), targetFormat: format)
        case nil:
            capture.onBuffer = onBuffer
            capture.onLevel = onLevel
            try capture.start(deviceID: nil, channel: selectedChannel,
                              gain: Float(gain), targetFormat: format)
        }
    }

    private func stopCaptures() {
        capture.stop()
        deckCapture.stop()
        timeshiftCapture.stop()
        capture.onBuffer = nil
        deckCapture.onBuffer = nil
        timeshiftCapture.onBuffer = nil
        levelMonitor.reset()
    }

    func stop() async {
        guard isRunning else { return }
        status = "Finishing…"
        await teardown()
        flushAutosave()
        status = cues.isEmpty ? "Stopped" : "Stopped — \(cues.count) captions saved"
    }

    private func teardown() async {
        capture.stop()
        deckCapture.stop()
        timeshiftCapture.stop()
        clearTask?.cancel()
        inputContinuation?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        resultsTask = nil
        analyzer = nil
        inputContinuation = nil
        isRunning = false
        levelMonitor.reset()
        volatileText = ""
        updateDisplay()
    }

    // MARK: - Results

    private func transcriptionStopped(_ message: String) {
        status = "Transcription stopped: \(message)"
    }

    private func handle(_ result: SpeechTranscriber.Result, arrived: Date) {
        lastActivity = Date()
        if let start = sessionStartedAt {
            // Engine delay: how long after the words were spoken the result came out of the speech engine.
            // Screen delay: how long it then waited for the app to show it.
            let engineDelay = arrived.timeIntervalSince(start) - result.range.end.seconds
            let screenDelay = Date().timeIntervalSince(arrived)
            if engineDelay.isFinite { levelMonitor.reportDelay(engine: engineDelay, screen: screenDelay) }
        }
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)

        if result.isFinal {
            volatileText = ""
            if !text.isEmpty {
                var words: [TimedWord] = []
                for run in result.text.runs {
                    let piece = String(result.text[run.range].characters)
                    if let range = run.audioTimeRange {
                        words.append(TimedWord(text: piece, start: range.start.seconds, end: range.end.seconds))
                    } else {
                        words.append(TimedWord(text: piece, start: nil, end: nil))
                    }
                }
                let newCues = CueBuilder.cues(from: words,
                                              fallbackStart: result.range.start.seconds,
                                              fallbackEnd: result.range.end.seconds,
                                              maxChars: style.maxCharsPerCue)
                // The previous caption must end before this one starts (no overlaps).
                if let first = newCues.first, let last = cues.indices.last, cues[last].end > first.start {
                    cues[last].end = max(cues[last].start + 0.04, first.start)
                }
                cues.append(contentsOf: newCues)
                finalizedTail = String((finalizedTail + " " + text).suffix(800))
            }
        } else {
            volatileText = text
        }
        updateDisplay()
    }

    /// Roll-up style: the newest words at the bottom, older lines scroll off the top.
    private func updateDisplay() {
        let combined = (finalizedTail + " " + volatileText).trimmingCharacters(in: .whitespaces)
        let lines = CueBuilder.lines(combined, width: style.charsPerLine)
        displayLines = Array(lines.suffix(style.lineCount))
    }

    func clearScreen() {
        finalizedTail = ""
        volatileText = ""
        displayLines = []
    }

    private func startClearTimer() {
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if !self.displayLines.isEmpty,
                   Date().timeIntervalSince(self.lastActivity) > self.style.clearAfterSeconds {
                    self.clearScreen()
                }
            }
        }
    }

    // MARK: - SRT

    /// Saves the SRT at most once a second, off the main thread, so long sessions stay responsive.
    private func autosave() {
        guard let url = autosaveURL else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.cues
            await Task.detached(priority: .utility) { try? SRT.write(snapshot, to: url) }.value
        }
    }
    private var autosaveTask: Task<Void, Never>?

    /// Writes the SRT right away (used when stopping).
    func flushAutosave() {
        autosaveTask?.cancel()
        guard let url = autosaveURL else { return }
        try? SRT.write(cues, to: url)
    }

    private static func makeAutosaveURL(_ startedAt: Date) -> URL? {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Live Captions", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        // Seconds included so the file name says exactly when 00:00:00 was (for Timeshift Player's
        // "A time of day" import).
        formatter.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        return folder.appendingPathComponent("Captions \(formatter.string(from: startedAt)).srt")
    }

    func exportSRT() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "srt") ?? .plainText]
        panel.nameFieldStringValue = autosaveURL?.lastPathComponent ?? "Captions.srt"
        if panel.runModal() == .OK, let url = panel.url {
            do { try SRT.write(cues, to: url); status = "Exported \(url.lastPathComponent)" }
            catch { status = "Export failed: \(error.localizedDescription)" }
        }
    }

    func revealAutosave() {
        guard let url = autosaveURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}


/// The input level meter's value, throttled to about 15 updates a second.
@MainActor
final class LevelMonitor: ObservableObject {
    @Published private(set) var level: Float = 0
    private var lastPublish = Date.distantPast
    private var peak: Float = 0

    func submit(_ value: Float) {
        peak = max(peak, value)
        let now = Date()
        guard now.timeIntervalSince(lastPublish) >= 0.066 else { return }
        lastPublish = now
        level = peak
        peak = 0
    }

    func reset() {
        peak = 0
        level = 0
        delayText = nil
        latestDelay = nil
    }

    /// e.g. "Delay 1.2 s (speech engine 1.1 s, screen 0.1 s)", updated twice a second.
    @Published private(set) var delayText: String?
    private var lastDelayPublish = Date.distantPast

    /// Latest total caption delay in seconds while captioning (for remote status); nil otherwise.
    private(set) var latestDelay: Double?

    func reportDelay(engine: Double, screen: Double) {
        latestDelay = max(0, engine) + max(0, screen)
        let now = Date()
        guard now.timeIntervalSince(lastDelayPublish) >= 0.5 else { return }
        lastDelayPublish = now
        let total = max(0, engine) + max(0, screen)
        delayText = String(format: "Delay %.1f s (speech engine %.1f s, screen %.1f s)",
                           total, max(0, engine), max(0, screen))
    }
}

/// The caption lines currently on the output window.
@MainActor
final class CaptionDisplay: ObservableObject {
    @Published var lines: [String] = []
}
