import AppKit
import KonvertCore

/// Undo's Trash: `NSWorkspace.recycle`, Finder's "Move to Trash", so everything Undo moves can be put back from the
/// Trash. It lives in the app, out of reach of KonvertCore and its tests (they use a folder of their own).
struct WorkspaceTrash: TrashCan {
    func recycle(_ urls: [URL]) async -> TrashResult {
        guard !urls.isEmpty else { return TrashResult(moved: [:]) }
        return await withCheckedContinuation { continuation in
            // Callable from any thread; the handler reports what moved and, if something didn't, why.
            NSWorkspace.shared.recycle(urls) { moved, error in
                continuation.resume(returning: TrashResult(moved: moved, error: error?.localizedDescription))
            }
        }
    }
}

/// The menu bar's Recent submenu: what it lists and offers per run. Shared by the menu (`MenuContent`) and the UI
/// snapshot, which draws the same lines.
enum RecentMenu {
    static let title = "Recent"
    static let maxRuns = 10
    static let clear = "Clear history"

    enum Action: String, CaseIterable {
        case reveal = "Reveal in Finder"
        case undo = "Undo"
        case retry = "Retry"
    }

    static func actions(for run: HistoryRun) -> [Action] {
        [.reveal] + (run.canUndo ? [.undo] : []) + (run.canRetry ? [.retry] : [])
    }

    /// Reveal needs something to show: a promised file that never arrived has neither output nor input.
    static func isEnabled(_ action: Action, for run: HistoryRun) -> Bool {
        action != .reveal || !run.revealCandidates.isEmpty
    }

    /// A failed run's error, above Retry, short enough for a menu.
    static func detail(for run: HistoryRun) -> String? {
        guard let error = run.error else { return nil }
        return error.count > 90 ? String(error.prefix(89)) + "…" : error
    }
}
