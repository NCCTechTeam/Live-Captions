import SwiftUI

struct ControlView: View {
    @EnvironmentObject var engine: CaptionEngine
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
        .onAppear { openWindow(id: "output") }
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
                TextField("8765", value: $engine.remotePort, format: .number.grouping(.never))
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
                Slider(value: $engine.gain, in: 0.25...4)
                Text(String(format: "%.1f×", engine.gain)).monospacedDigit().frame(width: 40)
            }

            LevelMeter(level: engine.level)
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
            if engine.cues.isEmpty {
                Text("Captions will appear here as they're finalized. You can fix words here or edit the SRT afterward.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach($engine.cues) { $cue in
                    HStack(alignment: .top) {
                        Text(SRT.timestamp(cue.start).prefix(8))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 62, alignment: .leading)
                        TextField("", text: $cue.text, axis: .vertical)
                            .textFieldStyle(.plain)
                    }
                }
            }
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
            Text("The SRT autosaves to Documents › Live Captions as you go. Timecodes start at 00:00:00 when you press Start.")
        }
    }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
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
