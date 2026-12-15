import AppKit
import UniformTypeIdentifiers

/// The Bitfocus Companion module package (.tgz) that build.sh bundles inside the app.
enum CompanionModule {
    static var bundledPackage: URL? {
        Bundle.main.urls(forResourcesWithExtension: "tgz", subdirectory: nil)?
            .first { $0.lastPathComponent.hasPrefix("ncc-livecaptions") }
    }

    /// Lets the user save the module package, e.g. to Downloads, ready to import into Companion.
    @MainActor
    static func save() {
        guard let source = bundledPackage else {
            // Not bundled in this build; the GitHub release has it.
            if let url = URL(string: "https://github.com/\(Updater.repository.isEmpty ? "NCCTechTeam/Live-Captions" : Updater.repository)/releases/latest") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save Companion Module"
        panel.message = "Save the module, then in Companion go to Modules › Import module package and choose this file."
        panel.nameFieldStringValue = source.lastPathComponent
        panel.allowedContentTypes = [UTType(filenameExtension: "tgz") ?? .data]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't save the Companion module"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
