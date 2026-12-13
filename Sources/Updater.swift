import Foundation
import AppKit
import SwiftUI

/// Checks the project's GitHub releases for a newer version and installs it in place.
///
/// Release convention: tag the GitHub release with the version (e.g. "v0.4" or "0.4") and attach
/// the "Live Captions.zip" that build.sh makes. The repository is set by GITHUB_REPO in build.sh.
@MainActor
final class Updater: ObservableObject {
    static let repository = (Bundle.main.object(forInfoDictionaryKey: "LCUpdateRepository") as? String ?? "")
        .trimmingCharacters(in: .whitespaces)
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    @Published var checksAutomatically: Bool = UserDefaults.standard.object(forKey: "autoUpdateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: "autoUpdateCheck") }
    }
    @Published private(set) var lastChecked: Date? = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    @Published private(set) var status = ""
    @Published private(set) var isBusy = false

    weak var engine: CaptionEngine?
    private var timer: Timer?
    private var started = false
    private var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: "skippedUpdateVersion") }
        set { UserDefaults.standard.set(newValue, forKey: "skippedUpdateVersion") }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: URL
        let assets: [Asset]
    }

    // MARK: Scheduling

    /// Call once at launch. Checks a few seconds after launch and then hourly whether a day has passed.
    func startAutomaticChecks() {
        guard !started else { return }
        started = true
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            checkIfDue()
        }
    }

    private func checkIfDue() {
        guard checksAutomatically, !isBusy else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 24 * 3600 { return }
        Task { await check(userInitiated: false) }
    }

    // MARK: Checking

    func check(userInitiated: Bool) async {
        guard !isBusy else { return }
        guard !Self.repository.isEmpty, let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest") else {
            status = "Update checking isn't set up in this build (no GitHub repository)."
            if userInitiated { alert(title: "Can't check for updates", text: status) }
            return
        }
        isBusy = true
        status = "Checking for updates…"
        defer { isBusy = false }

        do {
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("LiveCaptions/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            markChecked()
            if code == 404 {
                status = "No releases on GitHub yet."
                if userInitiated { alert(title: "No updates found", text: "There are no published releases on GitHub yet.") }
                return
            }
            guard code == 200 else { throw URLError(.badServerResponse) }

            let release = try JSONDecoder().decode(Release.self, from: data)
            let latest = Self.clean(release.tag_name)
            guard Self.isVersion(latest, newerThan: Self.currentVersion) else {
                status = "Up to date (version \(Self.currentVersion))."
                if userInitiated {
                    alert(title: "You're up to date", text: "Live Captions \(Self.currentVersion) is the newest version.")
                }
                return
            }
            status = "Version \(latest) is available."
            if !userInitiated && skippedVersion == latest { return }
            await offer(release, version: latest)
        } catch {
            status = "Couldn't check for updates: \(error.localizedDescription)"
            if userInitiated { alert(title: "Couldn't check for updates", text: error.localizedDescription) }
        }
    }

    private func markChecked() {
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: "lastUpdateCheck")
    }

    // MARK: Offering and installing

    private func offer(_ release: Release, version: String) async {
        let alert = NSAlert()
        alert.messageText = "Live Captions \(version) is available"
        var info = "You have version \(Self.currentVersion)."
        if let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            info += "\n\n" + (notes.count > 900 ? String(notes.prefix(900)) + "…" : notes)
        }
        if engine?.isRunning == true {
            info += "\n\nCaptioning is running. Installing will stop it and save the SRT first."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        NSApp.activate()

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            await install(release, version: version)
        case .alertThirdButtonReturn:
            skippedVersion = version
            status = "Skipped version \(version)."
        default:
            break
        }
    }

    private func install(_ release: Release, version: String) async {
        guard let asset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") }) else {
            alert(title: "This release has no app to download",
                  text: "Opening the release page on GitHub instead.")
            NSWorkspace.shared.open(release.html_url)
            return
        }

        let target = Bundle.main.bundleURL
        let folder = target.deletingLastPathComponent()
        guard !target.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: folder.path) else {
            alert(title: "Can't update in place",
                  text: "Live Captions needs to be in a folder you can change, such as Applications. Opening the release page instead.")
            NSWorkspace.shared.open(release.html_url)
            return
        }

        isBusy = true
        defer { isBusy = false }
        do {
            status = "Downloading version \(version)…"
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("LiveCaptionsUpdate-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let (downloaded, response) = try await URLSession.shared.download(from: asset.browser_download_url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let zip = work.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: downloaded, to: zip)

            status = "Preparing version \(version)…"
            let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
            try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
            try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])

            guard let newApp = Self.findApp(in: unpacked),
                  Bundle(url: newApp)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                throw NSError(domain: "Updater", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "The download didn't contain Live Captions."])
            }
            // Clear the "downloaded from the internet" flag and sign it for this Mac — the same
            // thing the Terminal commands in the README do.
            try await Self.run("/usr/bin/xattr", ["-cr", newApp.path])
            try await Self.run("/usr/bin/codesign", ["--force", "--deep", "--preserve-metadata=entitlements",
                                                     "--sign", "-", newApp.path])

            if engine?.isRunning == true { await engine?.stop() }
            engine?.stopCheck()

            // A small script swaps the app once this copy has quit, then opens the new one.
            let script = work.appendingPathComponent("install.sh")
            try """
            #!/bin/sh
            PID="$1"; NEW="$2"; TARGET="$3"
            while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done
            if /bin/rm -rf "$TARGET" && /usr/bin/ditto "$NEW" "$TARGET"; then
              /usr/bin/xattr -cr "$TARGET"
              /usr/bin/open "$TARGET"
            else
              /usr/bin/open -R "$NEW"
            fi
            """.write(to: script, atomically: true, encoding: .utf8)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, target.path]
            try process.run()

            status = "Restarting…"
            NSApp.terminate(nil)
        } catch {
            status = "Update failed: \(error.localizedDescription)"
            alert(title: "Couldn't install the update", text: error.localizedDescription)
        }
    }

    // MARK: Helpers

    private func alert(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }

    static func clean(_ tag: String) -> String {
        var t = tag.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("v") { t.removeFirst() }
        return t
    }

    /// Compares dotted version numbers: 0.10 > 0.9, 1.0 == 1.0.0.
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func findApp(in folder: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if let app = items.first(where: { $0.pathExtension == "app" }) { return app }
        for item in items where item.hasDirectoryPath {
            if let app = findApp(in: item) { return app }
        }
        return nil
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "Updater", code: Int(process.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: "\((tool as NSString).lastPathComponent) failed (\(process.terminationStatus))."])
            }
        }.value
    }
}

/// The "Updates" section of the settings window.
struct UpdatesSection: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: Updater.currentVersion)
            Toggle("Check for updates automatically (daily)", isOn: $updater.checksAutomatically)
            HStack {
                Button("Check for Updates") { Task { await updater.check(userInitiated: true) } }
                    .disabled(updater.isBusy)
                if updater.isBusy { ProgressView().controlSize(.small) }
                Spacer()
            }
            if !updater.status.isEmpty {
                Text(updater.status).foregroundStyle(.secondary)
            } else if let last = updater.lastChecked {
                Text("Last checked \(last.formatted(date: .abbreviated, time: .shortened))")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
