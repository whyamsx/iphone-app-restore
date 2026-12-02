import Foundation

// Apple documents the Finder backup location. Info.plist app fields are best-effort metadata.
// https://support.apple.com/en-us/108809
struct BackupReader {
    private static let maximumPlistSize = 32 * 1024 * 1024

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MobileSync/Backup", isDirectory: true)
    }

    static func load(_ folder: URL) throws -> [PhoneBackup] {
        let info = folder.appendingPathComponent("Info.plist")
        if FileManager.default.fileExists(atPath: info.path) { return [try read(info)] }
        let directories = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )
        var backups: [PhoneBackup] = []
        for directory in directories where (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let info = directory.appendingPathComponent("Info.plist")
            guard FileManager.default.fileExists(atPath: info.path) else { continue }
            backups.append(try read(info))
        }
        return backups.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private static func read(_ file: URL) throws -> PhoneBackup {
        let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard metadata.isRegularFile == true, let size = metadata.fileSize, size < maximumPlistSize,
              let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
                as? [String: Any] else {
            throw AppError.message("Не удалось прочитать список приложений в Info.plist этой копии.")
        }
        let folder = file.deletingLastPathComponent()
        let name = (info["Display Name"] as? String) ?? (info["Device Name"] as? String) ?? "Локальная копия"
        let date = info["Last Backup Date"] as? Date
        let phoneID = (info["Target Identifier"] as? String) ?? (info["Unique Identifier"] as? String)
        let details = info["Applications"] as? [String: Any] ?? [:]
        let keys = Set(info["Installed Applications"] as? [String] ?? []).union(details.keys)
        let apps = keys.filter { !$0.isEmpty }.map { bundleID -> CatalogEntry in
            let app = details[bundleID] as? [String: Any] ?? [:]
            let store = StoreAppMetadata.read(app["iTunesMetadata"], forBundleID: bundleID)
            let title = store?.name ?? (app["CFBundleDisplayName"] as? String)?.nonempty ?? bundleID
            let storeVersion = store?.versionID.map { StoreVersion(id: $0, name: store?.version) }
            return CatalogEntry(
                id: bundleID, name: title, bundleID: bundleID, storeID: store?.itemID,
                version: store?.version, date: date, storeVersion: storeVersion
            )
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return PhoneBackup(id: folder, phoneID: phoneID, name: name, date: date, apps: apps)
    }

}
