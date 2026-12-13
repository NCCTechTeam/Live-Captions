# Controlling Live Captions from Bitfocus Companion

Live Captions has a built-in control port (default **8766**). You don't need a custom Companion module: the standard **Generic: HTTP Requests** or **Generic: TCP/UDP** module works.

The control port is open whenever the app is running. The app's **Remote control** section shows this Mac's address, e.g. `http://192.168.1.50:8766/toggle`.

## Option A: Generic HTTP (simplest)

1. In Companion, go to **Connections**, add **Generic: HTTP Requests**.
2. Set the **Base URL** to `http://<Mac IP>:8766` (use `http://127.0.0.1:8766` if Companion runs on the same Mac).
3. Make a button and add the action **GET**, with **URI** set to the full address plus one of the commands below, e.g. `http://<Mac IP>:8766/toggle`. (Entering only `/toggle` may not work.)

## Option B: Generic TCP

1. Add **Generic: TCP/UDP**, protocol **TCP**, host = the Mac's IP, port **8766**.
2. Button action: **Send Command**, e.g. `toggle`, with the line ending set to `\r\n` (or `\n`).

## Commands

| Command | HTTP | TCP |
|---|---|---|
| Play / pause toggle | `/toggle` | `toggle` |
| Play | `/play` | `play` |
| Pause | `/pause` | `pause` |
| Stop (back to start) | `/stop` | `stop` |
| Restart from top | `/restart` | `restart` |
| Next caption | `/next` | `next` |
| Previous caption | `/prev` | `prev` |
| Forward 5 s (or N) | `/forward` or `/forward/10` | `forward 10` |
| Back 5 s (or N) | `/back` or `/back/10` | `back 10` |
| Jump to a time | `/seek?t=00:01:30` or `/seek/90` | `seek 00:01:30` |
| Load an SRT file | `/load?path=/Users/you/Captions.srt` | `load /Users/you/Captions.srt` |
| Hide captions | `/hide` | `hide` |
| Show captions | `/show` | `show` |
| Hide/show toggle | `/togglehide` | `togglehide` |
| Clear screen | `/clear` | `clear` |
| Start live captioning | `/live/start` | `live start` |
| Stop live captioning | `/live/stop` | `live stop` |
| Live on/off toggle | `/live/toggle` | `live toggle` |
| Get state only | `/status` | `status` |

Commands aren't case-sensitive, and `/api/toggle` works too.

Every command replies with the current state as JSON, for example:

```json
{"cue":12,"cueCount":240,"delay":0,"duration":1834.2,"file":"Keynote.srt","hidden":false,"live":false,"mode":"playing","ok":true,"playing":true,"position":95.4,"text":"Thank you all for coming tonight","timecode":"00:01:35"}
```

## Troubleshooting

- **Nothing happens from another computer:** macOS may have asked "Allow incoming network connections?" the first time Live Captions opened. Choose Allow, or turn it on in System Settings › Network › Firewall › Options.
- **"Control port unavailable":** another app is using 8766. (Timeshift Recorder uses 8765, so the two can run on the same Mac.) Change the port in the app, press Apply, and update Companion.
- **Test without Companion:** open `http://127.0.0.1:8766/status` in a browser on the Mac.
