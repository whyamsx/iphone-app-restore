import AppKit
import Combine
import Foundation

@MainActor
final class LibraryModel: ObservableObject {
    enum Section: String, CaseIterable, Identifiable {
        case purchases = "Покупки Apple"
        case phone = "На устройстве"
        case backups = "Резервные копии"

        var id: Section { self }
        var icon: String {
            switch self {
            case .purchases: "bag"
            case .phone: "iphone"
            case .backups: "externaldrive"
            }
        }
    }

    enum Transfer {
        case save(URL)
        case install(Phone)
    }

    @Published var section: Section = .purchases
    @Published var query = ""
    @Published var showOnlyMissing = false
    @Published var phoneID: String?
    @Published var backupID: URL?
    @Published private(set) var phones: [Phone] = []
    @Published private(set) var phoneApps: [DeviceApp] = []
    @Published private(set) var backups: [PhoneBackup] = []
    @Published private(set) var account: StoreAccount?
    @Published private(set) var purchases: [StorePurchase] = []
    @Published private(set) var purchasesLoaded = false
    @Published private(set) var storeStatus: String?
    @Published private var storeIDCheck: (id: Int64, platform: String, feedback: String)?
    @Published private(set) var phoneStatus: String?
    @Published private(set) var backupStatus: String?
    @Published private(set) var scanningPhones = false
    @Published private(set) var loadingApps = false
    @Published private(set) var handlingBackups = false
    @Published private(set) var activity: String?
    @Published var message: Notice?

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    let toolkit: Toolkit
    private var loadedPhoneID: String?
    private var phoneAppsRequest = 0
    private var selectedBackupFolder = BackupReader.defaultFolder
    private var started = false
    private var waitingForSignIn = false

    init(toolkit: Toolkit = Toolkit()) { self.toolkit = toolkit }

    var phone: Phone? { phones.first { $0.id == phoneID } }
    var backup: PhoneBackup? { backups.first { $0.id == backupID } }
    var purchaseCount: Int { purchases.count }
    var queriedStoreID: Int64? { section == .purchases ? CatalogEntry.numericID(query) : nil }

    var storeIDFeedback: String? {
        guard let check = storeIDCheck, check.id == queriedStoreID,
              check.platform == (phone?.platform ?? "iphone") else { return nil }
        return check.feedback
    }

    var entries: [CatalogEntry] {
        var available: [CatalogEntry]
        switch section {
        case .purchases:
            let deviceApps = deviceEntries
            let deviceAppsByID = Dictionary(deviceApps.compactMap { app in
                app.storeID.map { ($0, app) }
            }, uniquingKeysWith: { first, _ in first })
            available = purchases.map { purchase in
                let deviceApp = deviceAppsByID[purchase.id]
                let bundleID = purchase.bundleID.nonempty ?? deviceApp?.bundleID
                let name = purchase.name.nonempty ?? deviceApp?.name ?? bundleID ?? "App Store ID \(purchase.id)"
                return CatalogEntry(id: "store-\(purchase.id)", name: name,
                                    bundleID: bundleID ?? "", storeID: purchase.id, version: purchase.version.nonempty,
                                    date: Self.parseDate(purchase.purchaseDate), storeVersion: deviceApp?.storeVersion)
            }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let matchedPurchaseIDs = Set(available.filter { $0.matches(query) }.compactMap(\.storeID))
                let purchaseIDs = Set(purchases.map(\.id))
                available += deviceApps.compactMap { app in
                    guard let id = app.storeID, !matchedPurchaseIDs.contains(id), app.matches(query) else { return nil }
                    var result = app
                    result.deviceSearchResult = !purchaseIDs.contains(id)
                    return result
                }
            }
        case .phone:
            available = deviceEntries
        case .backups:
            let knownIDs = purchaseIDsByBundle
            available = (backup?.apps ?? []).map { app in
                CatalogEntry(id: app.id, name: app.name, bundleID: app.bundleID,
                             storeID: app.storeID ?? knownIDs[app.bundleID], version: app.version, date: app.date,
                             storeVersion: app.storeVersion)
            }
        }
        let excluded = section == .purchases && showOnlyMissing ? installedBundles : []
        return available.filter { $0.matches(query) && !excluded.contains($0.bundleID) }
    }

    private var deviceEntries: [CatalogEntry] {
        guard loadedPhoneID == phoneID else { return [] }
        let knownIDs = purchaseIDsByBundle
        return phoneApps.map { app in
            let metadata = app.storeMetadata
            let name = app.displayName?.nonempty ?? metadata?.name ?? app.bundleName?.nonempty ?? app.bundleID
            let version = app.version?.nonempty ?? metadata?.version
            let storeVersion = metadata?.versionID.map { StoreVersion(id: $0, name: metadata?.version ?? version) }
            return CatalogEntry(id: app.bundleID, name: name, bundleID: app.bundleID,
                                storeID: app.itemID ?? knownIDs[app.bundleID], version: version, date: nil,
                                storeVersion: storeVersion)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var purchaseIDsByBundle: [String: Int64] {
        Dictionary(purchases.filter { !$0.bundleID.isEmpty }.map { ($0.bundleID, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    var installedBundles: Set<String> {
        guard loadedPhoneID == phoneID else { return [] }
        return Set(phoneApps.map(\.bundleID))
    }

    var knowsInstalledApps: Bool { loadedPhoneID != nil && loadedPhoneID == phoneID }

    var previousBundles: Set<String> {
        guard let phone else { return [] }
        return Set(backups.filter { $0.belongs(to: phone) }.flatMap { $0.apps.map(\.bundleID) })
    }

    func start() async {
        guard !started else { return }
        started = true
        async let device: Void = refreshPhones()
        async let archives: Void = refreshBackups()
        if toolkit.hasStoreSession { await refreshPurchases() }
        _ = await (device, archives)
    }

    func monitorUSB() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            await refreshPhones()
        }
    }

    func openSignIn() {
        guard activity == nil else { return }
        let launcher = toolkit.signInLauncher
        guard FileManager.default.isExecutableFile(atPath: launcher.path),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            message = Notice(title: "Не удалось открыть вход", detail: "Откройте готовое приложение .app с его встроенными инструментами.")
            return
        }
        waitingForSignIn = true
        NSWorkspace.shared.open([launcher], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in
                self.waitingForSignIn = false
                self.present(error, title: "Не удалось открыть Terminal")
            }
        }
    }

    func refreshAfterSignIn() async {
        guard waitingForSignIn, activity == nil, toolkit.hasStoreSession,
              let signedIn = try? await toolkit.account(),
              signedIn != account || !purchasesLoaded else { return }
        waitingForSignIn = false
        await refreshPurchases()
    }

    func signOut() async {
        guard activity == nil else { return }
        activity = "Выход из Apple Account…"
        defer { activity = nil }
        do {
            try await toolkit.signOut()
            waitingForSignIn = false
            account = nil
            purchases = []
            purchasesLoaded = false
            storeStatus = nil
            storeIDCheck = nil
        } catch { present(error, title: "Не удалось выйти") }
    }

    func refreshPurchases() async {
        guard activity == nil else { return }
        activity = "Проверяем Apple Account…"
        storeStatus = nil
        defer { activity = nil }
        do {
            let signedIn = try await toolkit.account()
            if signedIn != account {
                waitingForSignIn = false
                purchases = []
                purchasesLoaded = false
                storeIDCheck = nil
            }
            account = signedIn
            guard let signedIn else {
                storeStatus = "Войдите в Apple Account, с которого раньше загружали приложения."
                return
            }
            var byID: [Int64: StorePurchase] = [:]
            var page = 1
            var received = 0
            while true {
                activity = received == 0 ? "Получаем историю покупок…" : "Загружено записей: \(received)…"
                let batch = try await toolkit.purchases(page: page)
                guard batch.page == page, batch.count == batch.apps.count, (0...100).contains(batch.count),
                      batch.totalCount >= 0 else {
                    throw AppError.message("Apple вернула неожиданный ответ при загрузке истории.")
                }
                for purchase in batch.apps where purchase.id > 0 && purchase.isMobile { byID[purchase.id] = purchase }
                received += batch.count
                if received >= batch.totalCount || batch.count == 0 { break }
                page += 1
            }
            guard try await toolkit.account() == signedIn else {
                account = nil
                purchases = []
                purchasesLoaded = false
                throw AppError.message("Аккаунт сменился во время загрузки. Обновите список покупок.")
            }
            purchases = byID.values.sorted { ($0.purchaseDate ?? "", $0.id) > ($1.purchaseDate ?? "", $1.id) }
            purchasesLoaded = true
        } catch { storeStatus = error.localizedDescription }
    }

    func checkQueriedStoreID() async {
        guard activity == nil, let id = queriedStoreID, let signedIn = account else { return }
        let platform = phone?.platform ?? "iphone"
        activity = "Проверяем App Store ID \(id)…"
        storeIDCheck = nil
        defer { activity = nil }
        do {
            guard try await toolkit.account() == signedIn else {
                throw AppError.message("Apple Account сменился. Обновите покупки и повторите проверку ID.")
            }
            let count = try await toolkit.availableVersionCount(id: id, platform: platform)
            guard try await toolkit.account() == signedIn else {
                throw AppError.message("Apple Account сменился во время проверки ID.")
            }
            let feedback = count == 0
                ? "Apple вернула пустой список версий для App Store ID \(id)."
                : "Apple вернула список версий для App Store ID \(id) · Сборок: \(count)"
            storeIDCheck = (id, platform, feedback)
        } catch {
            storeIDCheck = (id, platform, error.localizedDescription)
        }
    }

    func refreshPhones() async {
        guard !scanningPhones else { return }
        scanningPhones = true
        defer { scanningPhones = false }
        do {
            let available = try await toolkit.phones()
            if available != phones { phones = available }
            if !available.contains(where: { $0.id == phoneID }) {
                phoneID = available.first?.id
            }
            if loadedPhoneID != phoneID {
                phoneApps = []
                loadedPhoneID = nil
            }
            if available.isEmpty { phoneStatus = nil }
        } catch { phoneStatus = error.localizedDescription }
    }

    func refreshPhoneApps() async {
        phoneAppsRequest += 1
        let request = phoneAppsRequest
        guard let target = phone else {
            phoneApps = []
            loadedPhoneID = nil
            loadingApps = false
            return
        }
        loadingApps = true
        phoneStatus = nil
        do {
            let found = try await toolkit.apps(on: target)
            if phoneID == target.id && phoneAppsRequest == request {
                phoneApps = found
                loadedPhoneID = target.id
            }
        } catch {
            if phoneID == target.id && phoneAppsRequest == request {
                phoneApps = []
                loadedPhoneID = nil
                phoneStatus = error.localizedDescription
            }
        }
        if phoneAppsRequest == request { loadingApps = false }
    }

    func refreshBackups(folder: URL? = nil) async {
        guard !handlingBackups else { return }
        handlingBackups = true
        defer { handlingBackups = false }
        let root = folder ?? selectedBackupFolder
        backupStatus = nil
        do {
            let found = try await Task.detached { try BackupReader.load(root) }.value
            selectedBackupFolder = root
            backups = found
            if !backups.contains(where: { $0.id == backupID }) { backupID = found.first?.id }
            if found.isEmpty { backupStatus = "В этой папке нет локальных копий с Info.plist." }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && folder == nil {
            backupStatus = "Локальные копии Finder не найдены. Можно выбрать папку с копией вручную."
        } catch { backupStatus = error.localizedDescription }
    }

    func transfer(id: Int64, name: String, version: StoreVersion? = nil, destination: Transfer) async {
        guard activity == nil, id > 0 else { return }
        let savedAccount = account
        let preferredPlatform = phone?.platform ?? "iphone"
        activity = "Скачиваем \(name)…"
        defer { activity = nil }
        do {
            guard let savedAccount, try await toolkit.account() == savedAccount else {
                throw AppError.message("Сначала войдите в нужный Apple Account и обновите покупки.")
            }
            let temporaryParent: URL
            let platform: String
            switch destination {
            case .save(let file):
                temporaryParent = file.deletingLastPathComponent()
                platform = preferredPlatform
            case .install(let target):
                temporaryParent = FileManager.default.temporaryDirectory
                platform = target.platform
            }
            let staging = temporaryParent.appendingPathComponent(".appreturn-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: staging) }
            let archive = staging.appendingPathComponent("\(id).ipa")
            try await toolkit.download(id: id, platform: platform, version: version, to: archive)
            guard try await toolkit.account() == savedAccount else {
                throw AppError.message("Аккаунт сменился. Повторите загрузку после обновления покупок.")
            }
            switch destination {
            case .save(let file):
                let manager = FileManager.default
                if manager.fileExists(atPath: file.path) {
                    _ = try manager.replaceItemAt(file, withItemAt: archive)
                } else {
                    try manager.moveItem(at: archive, to: file)
                }
                message = Notice(title: "IPA сохранён", detail: file.path)
            case .install(let target):
                try await install(archive, target: target, name: name)
            }
        } catch { present(error, title: "Не удалось восстановить \(name)") }
    }

    func installLocal(_ file: URL, target: Phone) async {
        guard activity == nil else { return }
        defer { activity = nil }
        do { try await install(file, target: target, name: file.deletingPathExtension().lastPathComponent) }
        catch { present(error, title: "Установка не завершена") }
    }

    private func install(_ file: URL, target: Phone, name: String) async throws {
        activity = "Устанавливаем \(name) на \(target.name)…"
        try await toolkit.install(file, on: target)
        if target.id == phoneID { await refreshPhoneApps() }
        message = Notice(title: "Установка завершена", detail: "\(name) · \(target.name)")
    }

    private func present(_ error: Error, title: String) {
        message = Notice(title: title, detail: error.localizedDescription)
    }

    private static let storeDate = ISO8601DateFormatter()

    private static func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        return storeDate.date(from: text)
    }
}
