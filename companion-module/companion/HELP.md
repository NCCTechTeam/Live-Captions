## Live Captions

Controls the **Live Captions** Mac app: start and stop live captioning, hide or show captions, and play back SRT caption files.

### Setup

1. Open Live Captions on the Mac. Under **Remote control** it shows this Mac's address and port (normally **8766**).
2. In this connection's settings, enter that **Mac address** and **Port**. Use `127.0.0.1` if Companion runs on the same Mac.
3. The connection turns green when Companion can reach the app.

### Ready-made buttons

Open the **Presets** tab and drag buttons onto a page:

- **Live captioning**: Start / Stop Captioning (red while live), Start, Stop, and Caption Delay (turns amber when captions fall more than 3 seconds behind).
- **Captions on screen**: Hide / Show (amber while hidden), Hide, Show, Clear Screen, and Caption on Screen (shows the current caption).
- **SRT playback**: Play / Pause (green while playing, blue while paused), Stop, Play from the Top, Previous / Next Caption, Back / Forward 5 Seconds, and Playback Position.
- **Status**: shows Live, Playing, Paused, Ready or Offline (grey when Companion can't reach the app).

### Actions

- **Live captioning**: Start / Stop, Start, Stop
- **Captions**: Hide / Show, Hide, Show, Clear screen
- **SRT playback**: Play / Pause, Play, Pause, Stop, Play from the top, Next caption, Previous caption, Skip forward, Skip back, Jump to time, Load an SRT file

### Feedbacks

Live captioning is running · Captions are hidden · SRT is playing · SRT is paused · Captions are falling behind (choose the number of seconds) · Can't reach Live Captions

### Variables

`status`, `connected`, `live`, `hidden`, `delay`, `delay_seconds`, `timecode`, `duration`, `caption_number`, `caption_count`, `caption_progress`, `caption_text`, `file`
