//
//  ExportSavePanel.swift
//  catalogue-it
//

#if os(macOS)
import AppKit
import UniformTypeIdentifiers

// MARK: - Export Save Panel

/// Saves an export already written to a temporary location: the panel offers the export's own
/// name, and a folder (the Photos export) is saved as a folder.
@MainActor
enum ExportSavePanel {
    /// `false` when the user cancels. The temporary copy is removed either way.
    @discardableResult
    static func save(_ url: URL) throws -> Bool {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if url.hasDirectoryPath {
            panel.allowedContentTypes = [.folder]
        } else if let type = UTType(filenameExtension: url.pathExtension) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return false }
        // The panel has already asked whether to replace what is there.
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.trashItem(at: destination, resultingItemURL: nil)
        }
        try FileManager.default.moveItem(at: url, to: destination)
        return true
    }
}
#endif
