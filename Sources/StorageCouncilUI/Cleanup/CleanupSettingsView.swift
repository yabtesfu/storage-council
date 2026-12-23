import AppKit
import SwiftUI

/// The folders whose contents the user allows to be moved to the Trash.
struct CleanupSettingsView: View {
    let cleanup: CleanupModel
    /// Broad folders the user chose, waiting for the warning to be answered.
    @State private var broadFolders: [URL] = []

    var body: some View {
        Form {
            Section {
                if cleanup.folders.isEmpty {
                    Text("No folders yet. Until you add one, nothing can be moved to the Trash.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(cleanup.folders, id: \.self) { folder in
                        FolderRow(folder: folder) { cleanup.removeFolder(folder) }
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Folder…", action: chooseFolders)
                }
            } header: {
                Text("Folders for cleanup")
            } footer: {
                Text("Items inside these folders can be moved to the Trash, each time only after you confirm. A folder listed here is not moved itself, unless it is inside another listed folder. System folders, the Applications folder, iCloud Drive, other cloud storage folders, your home folder itself and your Trash stay protected, even inside a folder listed here.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .alert(
            broadFolders.count == 1 ? "Allow cleanup in all of \(displayPath(broadFolders[0]))?" : "Allow cleanup in all of these folders?",
            isPresented: Binding(get: { !broadFolders.isEmpty }, set: { if !$0 { broadFolders = [] } })
        ) {
            // Return cancels, as in the cleanup sheet: adding needs a click.
            Button("Cancel", role: .cancel) { broadFolders = [] }
                .keyboardShortcut(.defaultAction)
            Button("Add Anyway") {
                cleanup.addFolders(broadFolders)
                broadFolders = []
            }
        } message: {
            Text("\(broadFolders.count == 1 ? "" : broadFolders.map(displayPath).joined(separator: ", ") + ". ")This covers app data and settings, such as mail, messages and saved passwords in the Library folder, so items there could be offered for the Trash. Each move still needs your confirmation.")
        }
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders whose contents Storage Council may move to the Trash after you confirm."
        guard panel.runModal() == .OK else { return }
        cleanup.addFolders(panel.urls.filter { !cleanup.isBroad($0) })
        broadFolders = panel.urls.filter(cleanup.isBroad)
    }
}

private func displayPath(_ url: URL) -> String {
    (url.path as NSString).abbreviatingWithTildeInPath
}

private struct FolderRow: View {
    let folder: URL
    let onRemove: () -> Void

    var body: some View {
        HStack {
            Label {
                Text(displayPath(folder))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                    .resizable()
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }
            .help(folder.path)
            Spacer()
            Button("Remove", action: onRemove)
                .accessibilityLabel("Remove \(displayPath(folder))")
                .help("Stop allowing cleanup in this folder. Nothing in it changes.")
        }
    }
}
