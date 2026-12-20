# Live Captions for Mac

Real-time lower-third captions from a live audio feed, using Apple's on-device speech engine (SpeechAnalyzer, macOS 26). Every finalized caption is also written to an SRT file you can polish afterward.

## What it does

- Listens to any Core Audio input: USB interface or mixer, built-in mic, or **Dante Virtual Soundcard**. You pick the exact channel the speaker is on (or mix all channels).
- Shows roll-up captions (2 lines by default) in a separate **Caption Output** window on a green, blue, magenta, or black background, ready to key.
- Autosaves an SRT to `~/Documents/Live Captions/` as it goes, with word-level timing. You can fix words in the app while it runs, or export the SRT to edit in Premiere, Resolve, Final Cut, Subtitle Edit, or any text editor.
- Runs fully offline once the language model has downloaded (first launch only).

## Download

Grab the latest **Live Captions.zip** from the [Releases](../../releases) page, unzip it, and drag **Live Captions** into Applications. Requires macOS 26.

The app isn't notarized by Apple, so macOS blocks it after download ("Apple could not verify…" or "damaged"). To fix that, move it to Applications and run these in Terminal:

```
xattr -cr "/Applications/Live Captions.app"
codesign --force --deep --sign - "/Applications/Live Captions.app"
```

You only need to do this once per Mac.

## Updating

Live Captions checks GitHub for a new version once a day (you can turn this off under **Updates** in the settings window). You can also click **Check for Updates** there, or choose **Live Captions › Check for Updates…**. When a new version is found, click **Install and Restart**. The app downloads it, replaces itself and reopens, so the Terminal commands above aren't needed again. If captioning is running, it's stopped and the SRT is saved first.

**Publishing an update:** raise the version in `build.sh`, build, then create a GitHub release whose tag is the new version (e.g. `v0.4`) and attach the **Live Captions.zip** that the build makes. Releases marked as drafts or pre-releases are ignored.

## Build from source

You only need Apple's Command Line Tools (`xcode-select --install`), not the Xcode app. In Terminal:

```
bash build.sh
```

That compiles the app, adds the icon, installs it in Applications and opens it.

## Using it at the event

1. Pick the **Device** and **Channel**. For a DeckLink or UltraStudio, choose the entry ending in **"— DeckLink direct"** for the input your SDI/HDMI signal is on. It reads the embedded audio straight from the card (Blackmagic Desktop Video must be installed), and needs that input to itself, so close any other app capturing it. To caption a Timeshift replay, choose **"Timeshift Player (this Mac)"** with Timeshift Player running on the same Mac. It hears exactly what the Player is playing out (SDI channels 1–8, so pick the channel the speech is on), with no cables or extra software. Turn it on in Timeshift Player under **Settings… › Companion › Live Captions** (on by default). For Dante, install Dante Virtual Soundcard, route the speaker's mic to a DVS channel in Dante Controller, then choose "Dante Virtual Soundcard" and that channel here.
2. Press **Check Input** to see the meter (and use **Listen**) before captioning starts, then set **Gain** so the meter sits mostly in the green while they talk. Checking holds the input like captioning does; press **Stop Checking** to release it. To hear exactly what the captioner hears, turn on **Listen** (it plays on the Mac's current sound output, so use headphones).
3. Type the speaker's name, organization, and any unusual words into **Names & special terms**.
4. Press **Start Captioning** (⌘↩). The first run downloads the language model.

### Getting captions into your video

- **OBS on the same Mac:** Add Source › macOS Screen Capture › Method: Window › "Caption Output". Right-click the source › Filters › add **Chroma Key** (green) or **Luma Key** (black background). Size the output window to 1920×1080 for crisp text.
- **Hardware switcher (ATEM, etc.) or vMix on another machine:** Drag Caption Output onto a second display output (HDMI into the switcher or capture card), make it full screen, and key it there.

### Shortcuts

- ⌘↩ Start/stop
- ⇧⌘H Hide captions on output (the SRT keeps recording)
- ⌘K Clear the screen

## Playing back an SRT

Under **SRT playback**, choose **Load › Open SRT File…** (or use this session's captions), then press play. Captions appear on the output window with the file's timing and line breaks. You can scrub, skip by caption, or jump ±5 seconds. ⇧⌘P toggles play/pause.

## Remote control

The app listens on port 8766 for commands over HTTP (or plain TCP). The address to use is shown in the app under **Remote control**.

### Bitfocus Companion: Live Captions module (easiest)

The **companion-module** folder holds a Companion module for Live Captions, with plain-English actions ("Live captioning: Start / Stop", "Captions: Hide"), status lights and ready-made buttons. It works with Companion 4.0 and later, including Companion 5.

1. In Live Captions, click **Download Companion Module…** under **Remote control** and save the file. (It's also attached to each GitHub release, or you can build it yourself: install Node.js 22+ from nodejs.org, then run `bash companion-module/build.sh`.)
2. In Companion, go to **Modules › Import module package** and choose the .tgz.
3. Go to **Connections**, add **Live Captions**, and enter the Mac's address and port (shown in the app under **Remote control**; use `127.0.0.1` if Companion runs on the same Mac).
4. Open the **Presets** tab and drag the buttons you want onto a page. They light up on their own: red while captioning is live, amber when captions are hidden or falling behind, green while an SRT is playing.

### Bitfocus Companion: Generic HTTP (no module needed)


1. In Companion, go to **Connections** and add **Generic: HTTP Requests**.
2. Set **Base URL** to the Mac's address and port, e.g. `http://192.168.1.50:8766`. Leave the other settings at their defaults.
3. On each button, add a **GET** action and set **URI** to the full address with the command on the end, e.g. `http://192.168.1.50:8766/toggle`. (Entering only `/toggle` in URI may not work.)

### Commands

Commands starting with `/live/` control **live captioning** (the same as the Start/Stop Captioning button). The others control **SRT playback** (playing back a loaded caption file) and what shows on the output.

**Live captioning**

| Command | What it does |
|---|---|
| `/live/start` | Start live captioning (begins a new SRT) |
| `/live/stop` | Stop live captioning and save the SRT |
| `/live/toggle` | Start / stop live captioning |

**SRT playback**

| Command | What it does |
|---|---|
| `/toggle` | Play / pause SRT playback |
| `/play` | Play SRT playback |
| `/pause` | Pause SRT playback |
| `/stop` | Stop playback and go back to the start |
| `/restart` | Play from the top |
| `/next` | Jump to the next caption |
| `/prev` | Jump to the previous caption |
| `/forward` or `/forward/10` | Skip ahead 5 seconds (or the number given) |
| `/back` or `/back/10` | Skip back 5 seconds (or the number given) |
| `/seek?t=00:01:30` or `/seek/90` | Jump to a time |
| `/load?path=/Users/you/Captions.srt` | Load an SRT file for playback |

**Output and status** (work in either mode)

| Command | What it does |
|---|---|
| `/hide` | Hide captions on the output |
| `/show` | Show captions on the output |
| `/togglehide` | Hide / show captions on the output |
| `/clear` | Clear the screen |
| `/status` | Change nothing; just return the current state |

### Button feedback

Every command replies with the app's current state as JSON, for example:

```json
{"cue":45,"cueCount":468,"delay":1.2,"duration":1834.2,"file":"Keynote.srt","hidden":false,"live":true,"mode":"live","ok":true,"playing":false,"position":95.4,"text":"He's risen, just as he said.","timecode":"00:01:35"}
```

To light up buttons, make a Companion trigger that runs about once a second and sends a GET to `http://<Mac IP>:8766/status`, storing the reply in a custom variable (e.g. `lc_status`). Then add internal feedbacks to your buttons that check that variable:

| Field | Values | Button idea |
|---|---|---|
| `live` | `true` / `false` | Red while live captioning is running |
| `delay` | seconds behind the speaker (0 when not captioning) | Warn (e.g. flash) when over 3 seconds |
| `hidden` | `true` / `false` | Amber when captions are hidden from the output |
| `mode` | `live`, `playing`, `paused`, `idle` | A color per state on a status button |
| `playing` | `true` / `false` | Lit Play/Pause button during SRT playback |
| `timecode` | e.g. `00:12:34` | Show the playback position as button text |
| `cue` / `cueCount` | e.g. `45` / `468` | "Caption 45 of 468" during playback |
| `text` | the caption on screen | A small confidence monitor on a button |
| `file` | e.g. `Keynote.srt` | Which SRT is loaded |

For a yes/no check, testing whether the variable contains the text (e.g. `"live":true`) works in any Companion version. To show a value such as `timecode` or `delay` on a button, use Companion's expression functions to read that field from the JSON (the exact function depends on your Companion version).

For plain TCP and troubleshooting, see **COMPANION.md**.

## Polishing the SRT

You can fix captions while it runs in the **Caption Editor** window (open it from the Captions section). Click a caption's words to edit them, or its start or end time (type a new time and press Return). **Shift-Return** splits a caption at the word break by the cursor, dividing the time at that word. **Shift-Delete** joins a caption onto the one above, and the result covers both captions' times. Only the captions you touch change; later captions keep their timing.

The SRT timecodes start at 00:00:00 when you press Start. If your recording started earlier or later, shift all subtitles by the difference in your editor (Premiere, Resolve, and Subtitle Edit all have a "shift" or "offset" option). Each cue is at most two 60-character lines.

## Notes and limits

- Expect roughly 0.5–1.5 seconds of lag; words may change slightly as the engine refines them before they lock in.
- Accuracy depends heavily on a clean feed. A direct mixer or Dante feed beats a room mic every time.
- The app remembers your input device, channel, Listen volume and control port between launches; the caption look settings (text size, lines, colors and so on) reset each time. Device and channel changes during captioning need a stop/start.

## License

MIT. See [LICENSE](LICENSE).
