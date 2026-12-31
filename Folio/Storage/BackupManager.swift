import Foundation

/// Keeps dated snapshots of the database. Attachments are immutable and never deleted, so any snapshot
/// can be restored together with the current attachments folder.
struct BackupManager {
    static let retainedCount = 30
    private static let filePrefix = "library-"

    let folder: URL

    func snapshots() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix(Self.filePrefix) && $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Creates today's snapshot unless there is one already.
    func createDailySnapshotIfNeeded(of database: NoteDatabase, now: Date = .now) throws {
        let day = Self.stamp(now).prefix(10)
        guard !snapshots().contains(where: { $0.lastPathComponent.hasPrefix(Self.filePrefix + day) }) else { return }
        try createSnapshot(of: database, now: now)
    }

    @discardableResult
    func createSnapshot(of database: NoteDatabase, now: Date = .now) throws -> URL {
        let destination = folder.appending(path: "\(Self.filePrefix)\(Self.stamp(now)).sqlite")
        guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else { return destination }
        try database.writeSnapshot(to: destination)
        for expired in snapshots().dropFirst(Self.retainedCount) {
            try FileManager.default.removeItem(at: expired)
        }
        return destination
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }
}
