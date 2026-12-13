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

## Build from source

You only need Apple's Command Line Tools (`xcode-select --install`), not the Xcode app. In Terminal:

```
bash build.sh
```

That compiles the app, adds the icon, installs it in Applications and opens it.

## Using it at the event

1. Pick the **Device** and **Channel**. For a DeckLink or UltraStudio, choose the entry ending in **"— DeckLink direct"** for the input your SDI/HDMI signal is on. It reads the embedded audio straight from the card (Blackmagic Desktop Video must be installed), and needs that input to itself, so close any other app capturing it. For Dante, install Dante Virtual Soundcard, route the speaker's mic to a DVS channel in Dante Controller, then choose "Dante Virtual Soundcard" and that channel here.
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

The app listens on port 8765 for commands like `/toggle`, `/play`, `/pause` and `/hide`, over HTTP or plain TCP. See **COMPANION.md** for Bitfocus Companion setup and the full command list.

## Polishing the SRT

You can fix captions while it runs in the **Caption Editor** window (open it from the Captions section). Click a caption's words to edit them, or its start or end time (type a new time and press Return). **Shift-Return** splits a caption at the word break by the cursor, dividing the time at that word. **Shift-Delete** joins a caption onto the one above, and the result covers both captions' times. Only the captions you touch change; later captions keep their timing.

The SRT timecodes start at 00:00:00 when you press Start. If your recording started earlier or later, shift all subtitles by the difference in your editor (Premiere, Resolve, and Subtitle Edit all have a "shift" or "offset" option). Each cue is at most two 60-character lines.

## Notes and limits

- Expect roughly 0.5–1.5 seconds of lag; words may change slightly as the engine refines them before they lock in.
- Accuracy depends heavily on a clean feed. A direct mixer or Dante feed beats a room mic every time.
- Settings reset each launch. Device and channel changes need a stop/start.
- This was written without being compiled on a Mac, so you may hit a small compile error with Xcode's latest SDK. Paste the error back to me and I'll fix it.

## License

MIT. See [LICENSE](LICENSE).
