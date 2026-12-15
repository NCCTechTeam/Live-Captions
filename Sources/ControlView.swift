import SwiftUI
import AppKit

struct ControlView: View {
    @EnvironmentObject var engine: CaptionEngine
    @EnvironmentObject var updater: Updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Form {
                liveSection
                playbackSection
                audioSection
                speechSection
                lookSection
                captionsSection
                remoteSection
                UpdatesSection(updater: updater)
            }
            .formStyle(.grouped)

            Divider()
            Text(engine.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(minWidth: 420, minHeight: 600)
        .onAppear {
            openWindow(id: "output")
            // Keep the settings window in front of the caption output.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                NSApp.windows.first { $0.title == "Live Captions" }?.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }
        }
    }

    // MARK: Sections

    private var liveSection: some View {
        Section {
            HStack {
                Button {
                    Task { engine.isRunning ? await engine.stop() : await engine.start() }
                } label: {
                    Label(engine.isRunning ? "Stop Captioning" : "Start Captioning",
                          systemImage: engine.isRunning ? "stop.circle.fill" : "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(engine.isRunning ? .red : .accentColor)
                .keyboardShortcut(.return, modifiers: [.command])

                Button {
                    engine.toggleCheck()
                } label: {
                    Label(engine.isChecking ? "Stop Checking" : "Check Input",
                          systemImage: engine.isChecking ? "waveform.slash" : "waveform")
                }
                .controlSize(.large)
                .disabled(engine.isRunning)
                .help("Show the meter and allow Listen without captioning. Releases the input when stopped.")
            }
            Toggle("Hide captions on output", isOn: $engine.captionsHidden)
                .keyboardShortcut("h", modifiers: [.command, .shift])
            HStack {
                Button("Clear Screen") { engine.clearScreen() }
                    .keyboardShortcut("k", modifiers: [.command])
                Spacer()
                Button("Show Output Window") { openWindow(id: "output") }
            }
        }
    }

    private var playbackSection: some View {
        Section {
            HStack {
                Text(engine.playbackFileName ?? "No SRT loaded")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(engine.playbackFileName == nil ? .secondary : .primary)
                Spacer()
                Menu("Load") {
                    Button("Open SRT File…") { engine.chooseSRTToPlay() }
                    Button("Use This Session's Captions") { engine.loadCurrentSessionForPlayback() }
                        .disabled(engine.cues.isEmpty)
                }
                .fixedSize()
            }

            if !engine.playbackCues.isEmpty {
                Slider(value: Binding(get: { engine.playbackPosition },
                                      set: { engine.seek(to: $0) }),
                       in: 0...max(engine.playbackDuration, 0.1))
                HStack {
                    Text(SRT.timestamp(engine.playbackPosition).prefix(8))
                    Spacer()
                    Text("\(engine.playbackCues.count) captions")
                    Spacer()
                    Text(SRT.timestamp(engine.playbackDuration).prefix(8))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

                HStack(spacing: 16) {
                    Button { engine.previousCue() } label: { Image(systemName: "backward.end.fill") }
                        .help("Previous caption")
                    Button { engine.nudge(-5) } label: { Image(systemName: "gobackward.5") }
                        .help("Back 5 seconds")
                    Button { engine.togglePlay() } label: {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill").frame(width: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .help("Play / Pause (⇧⌘P)")
                    Button { engine.stopPlayback() } label: { Image(systemName: "stop.fill") }
                        .help("Stop and return to the start")
                    Button { engine.nudge(5) } label: { Image(systemName: "goforward.5") }
                        .help("Forward 5 seconds")
                    Button { engine.nextCue() } label: { Image(systemName: "forward.end.fill") }
                        .help("Next caption")
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            }
        } header: {
            Text("SRT playback")
        } footer: {
            Text("Plays a caption file to the output window with its original timing. Stop live captioning first.")
        }
        .disabled(engine.isRunning)
    }

    private var remoteSection: some View {
        Section {
            HStack {
                Text("Port")
                TextField("8766", value: $engine.remotePort, format: .number.grouping(.never))
                    .frame(width: 80)
                Button("Apply") { engine.restartRemote() }
                Spacer()
            }
            Text(engine.remoteStatus)
                .foregroundStyle(.secondary)
            ForEach(CaptionEngine.localIPAddresses(), id: \.self) { ip in
                Text("http://\(ip):\(String(engine.remotePort))/toggle")
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
            HStack {
                Button("Download Companion Module…") { CompanionModule.save() }
                    .help("Save the Live Captions module for Bitfocus Companion, ready to import.")
                Spacer()
            }
            Text("In Companion, go to Modules › Import module package and choose the saved file. Then add a Live Captions connection and drag buttons from its Presets tab.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Remote control (Bitfocus Companion)")
        } footer: {
            Text("Commands: play, pause, toggle, stop, restart, next, prev, forward, back, seek, hide, show, togglehide, clear, live/start, live/stop, live/toggle, status. Works over HTTP or plain TCP on the same port.")
        }
    }

    private var audioSection: some View {
        Section("Audio input") {
            HStack {
                Picker("Device", selection: $engine.selectedDeviceID) {
                    ForEach(engine.devices) { device in
                        Text("\(device.name) (\(device.inputChannels) ch)").tag(Optional(device.id))
                    }
                }
                Button { engine.refreshDevices() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan audio devices")
            }
            .disabled(engine.isRunning)

            Picker("Channel", selection: $engine.selectedChannel) {
                Text("Mix all channels").tag(-1)
                ForEach(0..<(engine.selectedDevice?.inputChannels ?? 0), id: \.self) { ch in
                    Text("Channel \(ch + 1)").tag(ch)
                }
            }
            .disabled(engine.isRunning)

            HStack {
                Text("Gain")
                Slider(value: Binding(get: { 20 * log10(max(engine.gain, 0.0001)) },
                                      set: { engine.gain = pow(10, $0 / 20) }),
                       in: -12...20)
                Text(String(format: "%+.0f dB", 20 * log10(max(engine.gain, 0.0001))))
                    .monospacedDigit().frame(width: 52, alignment: .trailing)
            }

            LevelMeter(monitor: engine.levelMonitor)
            DelayReadout(monitor: engine.levelMonitor)

            HStack {
                Toggle("Listen", isOn: $engine.monitorOn)
                    .help("Play the audio being captioned on this Mac's sound output. Use headphones to avoid feedback.")
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $engine.monitorVolume, in: 0...1)
                    .disabled(!engine.monitorOn)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }
        }
    }

    private var speechSection: some View {
        Section {
            Picker("Language", selection: $engine.languageID) {
                ForEach(CaptionEngine.languages, id: \.id) { Text($0.name).tag($0.id) }
            }
            .disabled(engine.isRunning)

            VStack(alignment: .leading, spacing: 4) {
                Text("Names & special terms (one per line)")
                TextEditor(text: $engine.customVocabulary)
                    .font(.body)
                    .frame(height: 70)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
            }
            .disabled(engine.isRunning)
        } header: {
            Text("Speech")
        } footer: {
            Text("Add the speaker's name, organization, and unusual words before you start to help recognition.")
        }
    }

    private var lookSection: some View {
        Section("Lower third") {
            Picker("Background", selection: $engine.style.key) {
                ForEach(KeyBackground.allCases) { Text($0.rawValue).tag($0) }
            }
            Stepper("Text size: \(Int(engine.style.fontSize))", value: $engine.style.fontSize, in: 20...100, step: 2)
            Stepper("Lines on screen: \(engine.style.lineCount)", value: $engine.style.lineCount, in: 1...4)
            Stepper("Characters per line: \(engine.style.charsPerLine)", value: $engine.style.charsPerLine, in: 20...70)
            HStack {
                Text("Box opacity")
                Slider(value: $engine.style.boxOpacity, in: 0...1)
            }
            HStack {
                Text("Box width")
                Slider(value: $engine.style.boxWidth, in: 0.4...1)
            }
            HStack {
                Text("Height from bottom")
                Slider(value: $engine.style.bottomMargin, in: 0...0.4)
            }
            ColorPicker("Text color", selection: $engine.style.textColor, supportsOpacity: false)
            ColorPicker("Box color", selection: $engine.style.boxColor, supportsOpacity: false)
            Stepper("Clear after \(Int(engine.style.clearAfterSeconds))s of silence",
                    value: $engine.style.clearAfterSeconds, in: 2...30)
        }
    }

    private var captionsSection: some View {
        Section {
            Button("Open Caption Editor") { openWindow(id: "captions") }
            Text("Edit words or times in the Caption Editor window, or the SRT afterward. Shift-Return splits a caption at the cursor; Shift-Delete joins it to the one above.")
                .foregroundStyle(.secondary)
        } header: {
            HStack {
                Text("Captions (\(engine.cues.count))")
                Spacer()
                Button("Show SRT in Finder") { engine.revealAutosave() }
                    .disabled(engine.autosaveURL == nil)
                Button("Export SRT…") { engine.exportSRT() }
                    .disabled(engine.cues.isEmpty)
            }
        } footer: {
            if let started = engine.sessionStartedAt {
                Text("SRT 00:00:00 = \(started.formatted(date: .omitted, time: .standard)). For Timeshift Player, import with \"A time of day\" and enter this time. The SRT autosaves to Documents › Live Captions.")
            } else {
                Text("The SRT autosaves to Documents › Live Captions as you go. Timecodes start at 00:00:00 when you press Start.")
            }
        }
    }
}

struct DelayReadout: View {
    @ObservedObject var monitor: LevelMonitor
    var body: some View {
        if let text = monitor.delayText {
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

struct LevelMeter: View {
    @ObservedObject var monitor: LevelMonitor
    var body: some View {
        let level = monitor.level
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.9 ? Color.red : level > 0.7 ? Color.yellow : Color.green)
                    .frame(width: geo.size.width * CGFloat(level))
                    .animation(.linear(duration: 0.08), value: level)
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Input level")
    }
}
