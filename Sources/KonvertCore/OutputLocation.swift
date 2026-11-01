import Foundation

/// Where a run's files went, for the done toast's second line: the folder as Finder names it, with its parent
/// ("in Documents › KAS"), just the folder at the top of the home folder ("in Downloads"), or how many folders a batch
/// spread over ("in 3 folders"). Folder outputs (Split pages, Extract) count by the folder they're in.
public enum OutputLocation {
    public static func describe(_ outputs: [URL], home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                fileManager: FileManager = .default) -> String? {
        let folders = Set(outputs.map { $0.standardizedFileURL.deletingLastPathComponent().path })
        guard let only = folders.first else { return nil }
        guard folders.count == 1 else { return "in \(folders.count) folders" }
        let homePath = home.standardizedFileURL.path
        if only == homePath { return "in your home folder" }
        let folder = URL(fileURLWithPath: only)
        let name = fileManager.displayName(atPath: only)
        let parent = folder.deletingLastPathComponent().path
        if parent == homePath || parent == "/" || parent == "/Volumes" { return "in \(name)" }
        return "in \(fileManager.displayName(atPath: parent)) › \(name)"
    }
}
