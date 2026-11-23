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
    @Published var devices: [AudioInputDevice] = []
    @Published var selectedDeviceID: AudioDeviceID?
    @Published var selectedChannel = -1                 // -1 = mix all channels
    @Published var gain: Double = 1 { didSet { capture.setGain(Float(gain)) } }
    @Published var level: Float = 0                     // 0…1 for the meter

    // Speech
    @Published var languageID = "en-US"
    @Published var customVocabulary = ""                // one name/term per line

    // Output
    @Published var style = CaptionStyle()
    @Published var captionsHidden = false
    @Published var displayLines: [String] = []

    // Session
    @Published var isRunning = false
    @Published var status = "Ready"
    @Published var cues: [CaptionCue] = [] { didSet { autosave() } }
    @Published var autosaveURL: URL?

    private var finalizedTail = ""
    private var volatileText = ""
    private var lastActivity = Date()

    private let capture = AudioCapture()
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
    @Published var remotePort: Int = UserDefaults.standard.object(forKey: "remotePort") as? Int ?? 8765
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
        refreshDevices()
        remote.engine = self
        restartRemote()
    }

    func restartRemote() {
        UserDefaults.standard.set(remotePort, forKey: "remotePort")
        remote.start(port: remotePort)
    }

    func refreshDevices() {
        devices = AudioDevices.inputDevices()
        if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
            selectedDeviceID = AudioDevices.defaultInputDeviceID() ?? devices.first?.id
        }
    }

    var selectedDevice: AudioInputDevice? { devices.first { $0.id == selectedDeviceID } }

    // MARK: - Start / stop

    func start() async {
        guard !isRunning else { return }
        stopPlayback()
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                status = "Microphone access is off. Turn it on in System Settings → Privacy & Security → Microphone."
                return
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
            cues = []
            finalizedTail = ""
            volatileText = ""
            displayLines = []
            autosaveURL = Self.makeAutosaveURL()

            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            inputContinuation = continuation
            self.analyzer = analyzer

            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        self?.handle(result)
                    }
                } catch {
                    self?.status = "Transcription stopped: \(error.localizedDescription)"
                }
            }

            try await analyzer.start(inputSequence: stream)

            capture.onBuffer = { buffer in continuation.yield(AnalyzerInput(buffer: buffer)) }
            capture.onLevel = { [weak self] rms in
                let db = 20 * log10(max(rms, 0.000_01))
                let normalized = max(0, min(1, (db + 60) / 60))
                Task { @MainActor in self?.level = normalized }
            }
            try capture.start(deviceID: selectedDeviceID, channel: selectedChannel,
                              gain: Float(gain), targetFormat: format)

            isRunning = true
            lastActivity = Date()
            startClearTimer()
            status = "Live — captioning \(selectedDevice?.name ?? "input")"
        } catch {
            status = error.localizedDescription
            await teardown()
        }
    }

    func stop() async {
        guard isRunning else { return }
        status = "Finishing…"
        await teardown()
        status = cues.isEmpty ? "Stopped" : "Stopped — \(cues.count) captions saved"
    }

    private func teardown() async {
        capture.stop()
        clearTask?.cancel()
        inputContinuation?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        resultsTask = nil
        analyzer = nil
        inputContinuation = nil
        isRunning = false
        level = 0
        volatileText = ""
        updateDisplay()
    }

    // MARK: - Results

    private func handle(_ result: SpeechTranscriber.Result) {
        lastActivity = Date()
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

    private func autosave() {
        guard let url = autosaveURL else { return }
        try? SRT.write(cues, to: url)
    }

    private static func makeAutosaveURL() -> URL? {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Live Captions", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' h.mm a"
        return folder.appendingPathComponent("Captions \(formatter.string(from: Date())).srt")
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
