import Foundation
import Network

/// A small control server so Bitfocus Companion (or anything else) can drive the app.
///
/// One port speaks two protocols:
///  • HTTP  — e.g. GET http://<mac-ip>:8766/toggle   (Companion "Generic: HTTP Requests")
///  • TCP   — send a line like "toggle\r\n"          (Companion "Generic: TCP/UDP")
/// Every command replies with the current state as JSON.
@MainActor
final class RemoteControl {
    weak var engine: CaptionEngine?
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]

    func start(port: Int) {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else {
            engine?.remoteStatus = "Invalid port"
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    switch state {
                    case .ready:
                        self?.engine?.remoteStatus = "Listening on port \(port)"
                    case .failed(let error):
                        self?.engine?.remoteStatus = "Control port \(port) unavailable: \(error.localizedDescription)"
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            engine?.remoteStatus = "Couldn't open port \(port): \(error.localizedDescription)"
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        buffers.removeAll()
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        buffers[id] = Data()
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.drop(id)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive(on: connection)
    }

    private func drop(_ id: ObjectIdentifier) {
        connections[id] = nil
        buffers[id] = nil
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let id = ObjectIdentifier(connection)
                if let data, !data.isEmpty {
                    self.buffers[id, default: Data()].append(data)
                    self.process(connection)
                }
                if isComplete || error != nil {
                    connection.cancel()
                    self.drop(id)
                } else if self.connections[id] != nil {
                    self.receive(on: connection)
                }
            }
        }
    }

    private func process(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard var data = buffers[id] else { return }
        if data.count > 65_536 { connection.cancel(); drop(id); return }  // ignore garbage
        let text = String(decoding: data, as: UTF8.self)

        let methods = ["GET ", "POST ", "PUT ", "HEAD ", "OPTIONS "]
        if methods.contains(where: { text.uppercased().hasPrefix($0) }) {
            // HTTP: wait for the end of the headers, answer once, close.
            guard let headerEnd = text.range(of: "\r\n\r\n") ?? text.range(of: "\n\n") else { return }
            let requestLine = text[..<headerEnd.lowerBound].split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let parts = requestLine.split(separator: " ")
            let target = parts.count > 1 ? String(parts[1]) : "/"
            let isOptions = requestLine.uppercased().hasPrefix("OPTIONS")
            let body = isOptions ? "" : run(target: target)
            let response = "HTTP/1.1 200 OK\r\n"
                + "Content-Type: application/json\r\n"
                + "Access-Control-Allow-Origin: *\r\n"
                + "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
                + "Content-Length: \(body.utf8.count)\r\n"
                + "Connection: close\r\n\r\n"
                + body
            buffers[id] = Data()
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            return
        }

        // Plain TCP: one command per line; the connection stays open.
        while let newline = data.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = String(decoding: data[data.startIndex..<newline], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            data = data[data.index(after: newline)...]
            guard !line.isEmpty else { continue }
            let reply = run(target: line) + "\r\n"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
        }
        buffers[id] = Data(data)
    }

    /// Turns "/seek?t=90", "/api/seek/90", "seek 90" or "SEEK=90" into ("seek", "90").
    private func run(target: String) -> String {
        guard let engine else { return "{}" }
        var path = target.removingPercentEncoding ?? target
        var argument: String?

        if let q = path.firstIndex(of: "?") {
            let query = path[path.index(after: q)...]
            path = String(path[..<q])
            argument = query.split(separator: "&").first.map { pair in
                let kv = pair.split(separator: "=", maxSplits: 1)
                return String(kv.count == 2 ? kv[1] : kv[0])
            }
        }
        // "load" takes a file path, which contains slashes, so handle it before splitting.
        var bare = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if bare.lowercased().hasPrefix("api/") { bare = String(bare.dropFirst(4)) }
        if bare.lowercased().hasPrefix("load") {
            let rest = bare.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: " ="))
            return engine.handleRemote("load", argument ?? rest)
        }

        path = path.replacingOccurrences(of: "=", with: " ")
        var pieces = path.split(whereSeparator: { $0 == "/" || $0 == " " }).map { $0.lowercased() }
        if pieces.first == "api" { pieces.removeFirst() }
        if pieces.first == "live", pieces.count > 1 {           // "live/start" → "livestart"
            pieces = ["live" + pieces[1]] + pieces.dropFirst(2)
        }
        let command = pieces.first ?? "status"
        if argument == nil, pieces.count > 1 { argument = pieces[1] }
        return engine.handleRemote(command, argument)
    }
}

extension CaptionEngine {
    /// Executes a remote command and returns the resulting state as JSON.
    func handleRemote(_ command: String, _ argument: String?) -> String {
        var error: String?
        switch command {
        case "play":                         play()
        case "pause":                        pause()
        case "toggle", "playpause":          togglePlay()
        case "stop":                         stopPlayback()
        case "restart":                      restartPlayback()
        case "next":                         nextCue()
        case "prev", "previous":             previousCue()
        case "forward", "ff":                nudge(Double(argument ?? "") ?? 5)
        case "back", "rewind", "rw":         nudge(-(Double(argument ?? "") ?? 5))
        case "seek", "goto":
            if let t = argument.flatMap(SRT.parseTime) { seek(to: t) } else { error = "seek needs a time, e.g. seek?t=90 or seek/00:01:30" }
        case "hide":                         captionsHidden = true
        case "show":                         captionsHidden = false
        case "togglehide":                   captionsHidden.toggle()
        case "clear":                        clearScreen()
        case "load":
            if let path = argument, !path.isEmpty {
                loadSRT(from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
            } else { error = "load needs a file path" }
        case "livestart", "startlive":       Task { await start() }
        case "livestop", "stoplive":         Task { await stop() }
        case "livetoggle", "togglelive":     Task { isRunning ? await stop() : await start() }
        case "status", "state", "":          break
        default:                             error = "Unknown command '\(command)'"
        }
        return remoteStateJSON(error: error)
    }

    func remoteStateJSON(error: String? = nil) -> String {
        let index = currentPlaybackCueIndex
        var state: [String: Any] = [
            "ok": error == nil,
            "mode": isRunning ? "live" : (isPlaying ? "playing" : (playbackPosition > 0 ? "paused" : "idle")),
            "live": isRunning,
            "playing": isPlaying,
            "hidden": captionsHidden,
            "position": (currentPlaybackTime * 1000).rounded() / 1000,
            "duration": (playbackDuration * 1000).rounded() / 1000,
            "timecode": String(SRT.timestamp(currentPlaybackTime).prefix(8)),
            "cue": index.map { $0 + 1 } ?? 0,
            "cueCount": playbackCues.count,
            "text": displayLines.joined(separator: " "),
            "file": playbackFileName ?? "",
            // Seconds the captions are behind the speaker while live captioning; 0 otherwise.
            "delay": isRunning ? ((levelMonitor.latestDelay ?? 0) * 10).rounded() / 10 : 0
        ]
        if let error { state["error"] = error }
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// This Mac's IPv4 addresses on the local network, for typing into Companion.
    static func localIPAddresses() -> [String] {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: host))
            }
        }
        return addresses
    }
}
