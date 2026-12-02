import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct AppReturnApp: App {
    @StateObject private var library = LibraryModel()

    var body: some Scene {
        Window("AppReturn", id: "library") {
            LibraryView(model: library)
                .frame(minWidth: 740, minHeight: 480)
                .task { await library.start() }
                .task { await library.monitorUSB() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await library.refreshAfterSignIn() }
                }
                .onChange(of: library.phoneID) { _, _ in
                    Task { await library.refreshPhoneApps() }
                }
        }
        .defaultSize(width: 1020, height: 660)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

private struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    private let tint = Color(red: 0.22, green: 0.37, blue: 0.93)
    private var section: LibraryModel.Section { model.section }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 234)
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            VStack(spacing: 0) {
                header
                Divider()
                if let activity = model.activity {
                    HStack(alignment: .top, spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(activity).font(.callout).lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(tint.opacity(0.08))
                    Divider()
                }
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .tint(tint)
        .onChange(of: model.section) { _, _ in model.query = "" }
        .alert(item: $model.message) { notice in
            Alert(title: Text(notice.title), message: Text(notice.detail), dismissButton: .default(Text("OK")))
        }
    }

    private var sidebar: some View {
        ViewThatFits(in: .vertical) {
            sidebarSections.fixedSize(horizontal: false, vertical: true)
            ScrollView { sidebarSections }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var sidebarSections: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                Text("AppReturn").font(.title2.weight(.semibold))
            }
            .padding(.horizontal, 4)

            VStack(spacing: 4) {
                ForEach(LibraryModel.Section.allCases) { item in
                    Button {
                        model.section = item
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon).frame(width: 17)
                            Text(item.rawValue)
                            Spacer(minLength: 0)
                        }
                        .font(.callout.weight(section == item ? .semibold : .regular))
                        .foregroundStyle(section == item ? tint : Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(section == item ? tint.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(section == item ? [.isSelected] : [])
                }
            }

            Divider()
            accountPanel
            Divider()
            devicePanel
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accountPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Apple Account", systemImage: "person.crop.circle")
                .font(.headline)
            if let account = model.account {
                Text(account.email)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).help(account.email)
                    .textSelection(.enabled)
                Menu("Аккаунт") {
                    Button("Войти в другой аккаунт в Terminal") { model.openSignIn() }
                    Button("Выйти из аккаунта") { Task { await model.signOut() } }
                }
                .fixedSize()
                .disabled(model.activity != nil)
                .accessibilityLabel("Действия с Apple Account")
            } else {
                Button("Войти в Apple Account") { model.openSignIn() }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                    .disabled(model.activity != nil)
                Text("Вход через ipatool в Terminal")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
    }

    private var devicePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Устройство USB", systemImage: "iphone").font(.headline)
                Spacer(minLength: 0)
                Button {
                    Task {
                        await model.refreshPhones()
                        await model.refreshPhoneApps()
                    }
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .disabled(model.scanningPhones || model.loadingApps)
                    .help("Проверить подключение USB")
                    .accessibilityLabel("Проверить подключение USB")
            }
            if model.phones.isEmpty {
                Text("Подключите iPhone кабелем, разблокируйте его и подтвердите доверие к Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.phones.count == 1, let phone = model.phone {
                Text(phone.name).font(.subheadline).lineLimit(2).help(phone.name)
                if !phone.osVersion.isEmpty {
                    Text("iOS / iPadOS \(phone.osVersion)").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Picker("Устройство", selection: $model.phoneID) {
                    ForEach(model.phones) { phone in Text(phone.name).tag(Optional(phone.id)) }
                }
                .labelsHidden()
            }
        }
        .padding(.horizontal, 4)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    sectionTitle.fixedSize()
                    Spacer(minLength: 0)
                    actions
                }
                VStack(alignment: .leading, spacing: 9) {
                    sectionTitle
                    actions
                }
            }
            Text(subtitle)
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                searchField
                if model.queriedStoreID != nil {
                    Button("Проверить ID") {
                        Task { await model.checkQueriedStoreID() }
                    }
                    .fixedSize()
                    .disabled(model.account == nil || model.activity != nil)
                    .help("Запросить список версий у Apple по числовому App Store ID")
                }
            }
            if section == .purchases && model.knowsInstalledApps {
                Toggle("Скрыть установленные", isOn: $model.showOnlyMissing)
                    .toggleStyle(.checkbox)
            }
        }
        .padding(22)
    }

    private var sectionTitle: some View {
        Text(section.rawValue)
            .font(.system(size: 27, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private var actions: some View {
        HStack(spacing: 8) { headerActions }
            .fixedSize()
    }

    private var searchField: some View {
        let placeholder = section == .purchases ? "Название, App Store ID или ссылка Apple" : "Поиск приложений"
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $model.query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Поиск приложений")
                .frame(maxWidth: .infinity)
                .onSubmit { Task { await model.checkQueriedStoreID() } }
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Очистить поиск")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }

    private var subtitle: String {
        switch section {
        case .purchases:
            if model.purchasesLoaded { return "Приложения iOS и iPadOS в аккаунте · \(model.purchaseCount)" }
            return "Загрузки Apple Account. Поиск также проверяет подключённый iPhone."
        case .phone:
            return model.phone.map { "Установленные приложения · \($0.name)" } ?? "Приложения на подключённом iPhone или iPad."
        case .backups:
            return "Приложения, найденные в метаданных локальных копий."
        }
    }

    @ViewBuilder private var headerActions: some View {
        switch section {
        case .purchases:
            Button {
                Task { await model.refreshPurchases() }
            } label: { Label("Обновить покупки", systemImage: "arrow.clockwise") }
                .buttonStyle(.borderedProminent)
                .disabled(model.activity != nil)
        case .phone:
            Button {
                Task {
                    await model.refreshPhones()
                    await model.refreshPhoneApps()
                }
            } label: { Label("Обновить", systemImage: "arrow.clockwise") }
                .disabled(model.scanningPhones || model.loadingApps)
            Button("Установить IPA…", action: pickIPA)
                .buttonStyle(.borderedProminent)
                .disabled(model.phone == nil || model.activity != nil)
        case .backups:
            Button("Выбрать папку…", action: pickBackup)
                .buttonStyle(.borderedProminent)
                .disabled(model.handlingBackups)
        }
    }

    private var content: some View {
        let visible = model.entries
        let installed = model.installedBundles
        let previous = model.previousBundles
        return VStack(spacing: 0) {
            if let status = statusText {
                Label(status, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 11)
            }
            if section == .backups, !model.backups.isEmpty {
                Picker("Копия", selection: $model.backupID) {
                    ForEach(model.backups) { backup in
                        let date = backup.date?.formatted(date: .abbreviated, time: .shortened) ?? "без даты"
                        Text("\(date) · \(backup.name)").tag(Optional(backup.id))
                    }
                }
                .frame(maxWidth: 450)
                .help(model.backup?.name ?? "")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                Divider()
            }
            if let id = model.queriedStoreID, !visible.contains(where: { $0.storeID == id }) {
                catalogRow(CatalogEntry(id: "manual-\(id)", name: "App Store ID \(id)", bundleID: "", storeID: id,
                                        version: nil, date: nil), installed: false, previous: false)
                    .padding(.horizontal, 24)
                Divider()
            }
            if visible.isEmpty {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { entry in
                            catalogRow(entry, installed: installed.contains(entry.bundleID), previous: previous.contains(entry.bundleID))
                            Divider()
                        }
                    }
                    .padding(.horizontal, 24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusText: String? {
        switch section {
        case .purchases: model.storeIDFeedback ?? model.storeStatus
        case .phone: model.phoneStatus
        case .backups: model.backupStatus
        }
    }

    @ViewBuilder private var emptyState: some View {
        if section == .phone && (model.scanningPhones || model.loadingApps) || section == .backups && model.handlingBackups {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.query.isEmpty && !(section == .purchases && CatalogEntry.numericID(model.query) != nil) {
            ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass")
        } else if section == .purchases && model.query.isEmpty {
            if model.account == nil {
                ContentUnavailableView("Войдите в Apple Account", systemImage: "person.crop.circle", description: Text("Выберите аккаунт, с которого скачивали нужные приложения. После входа вернитесь в AppReturn."))
            } else if model.purchasesLoaded {
                ContentUnavailableView(model.showOnlyMissing && model.knowsInstalledApps ? "Нет отсутствующих приложений" : "Список покупок пуст",
                                       systemImage: "bag", description: Text("Если знаете числовой ID нужного приложения, введите его в поиск."))
            } else if model.activity == nil {
                ContentUnavailableView("Покупки ещё не загружены", systemImage: "bag")
            } else {
                Spacer()
            }
        } else if section == .phone {
            ContentUnavailableView(model.phone == nil ? "Подключите iPhone или iPad" : "Список приложений пуст", systemImage: "iphone")
        } else if section == .backups {
            ContentUnavailableView("Приложения в копии не найдены", systemImage: "externaldrive")
        } else {
            Spacer()
        }
    }

    private func catalogRow(_ entry: CatalogEntry, installed: Bool, previous: Bool) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "app.dashed")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.headline).lineLimit(2).textSelection(.enabled)
                let details = [entry.storeID.map { "ID \($0)" }, entry.version.map { "v\($0)" },
                               entry.date?.formatted(date: .abbreviated, time: .omitted),
                               entry.bundleID == entry.name ? nil : entry.bundleID.nonempty].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                        .help(details.joined(separator: " · "))
                }
                if entry.deviceSearchResult {
                    Label("Найдено на iPhone", systemImage: "iphone")
                        .foregroundStyle(.secondary).font(.caption)
                } else if section != .phone && installed {
                    Label("Установлено", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary).font(.caption)
                } else if section == .purchases && previous {
                    Label("Есть в копии iPhone", systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let id = entry.storeID {
                Menu {
                    Button("Скачать и установить") {
                        if let phone = model.phone {
                            Task { await model.transfer(id: id, name: entry.name, destination: .install(phone)) }
                        }
                    }.disabled(model.phone == nil)
                    Button("Сохранить IPA…") { saveIPA(id, name: entry.name) }
                    if let version = entry.storeVersion {
                        Button("Сохранить версию \(version.name ?? String(version.id))…") {
                            saveIPA(id, name: entry.name, version: version)
                        }
                    }
                } label: { Label("Восстановить", systemImage: "arrow.down") }
                    .fixedSize()
                    .disabled(model.account == nil || model.activity != nil)
                    .help(model.account == nil ? "Сначала войдите в Apple Account" : "Загрузить с серверов Apple по числовому ID")
            }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 61)
    }

    private func pickBackup() {
        let picker = NSOpenPanel()
        picker.prompt = "Открыть копии"
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.directoryURL = BackupReader.defaultFolder.deletingLastPathComponent()
        picker.begin { response in
            guard response == .OK, let url = picker.url else { return }
            Task { await model.refreshBackups(folder: url) }
        }
    }

    private func pickIPA() {
        guard let phone = model.phone else { return }
        let picker = NSOpenPanel()
        picker.prompt = "Установить"
        picker.canChooseDirectories = false
        if let ipa = UTType(filenameExtension: "ipa") { picker.allowedContentTypes = [ipa] }
        picker.begin { response in
            guard response == .OK, let url = picker.url else { return }
            Task { await model.installLocal(url, target: phone) }
        }
    }

    private func saveIPA(_ id: Int64, name: String, version: StoreVersion? = nil) {
        let picker = NSSavePanel()
        let suffix = version.map { "-\($0.id)" } ?? ""
        picker.nameFieldStringValue = "\(id)\(suffix).ipa"
        if let ipa = UTType(filenameExtension: "ipa") { picker.allowedContentTypes = [ipa] }
        picker.begin { response in
            guard response == .OK, let url = picker.url else { return }
            Task { await model.transfer(id: id, name: name, version: version, destination: .save(url)) }
        }
    }
}
