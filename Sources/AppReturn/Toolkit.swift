import Foundation

// Process launches each helper with a fixed executable and separate arguments.
// https://developer.apple.com/documentation/foundation/process
struct Toolkit: Sendable {
    enum Tool: String {
        case ipatool, idevice_id, ideviceinfo, ideviceinstaller
    }

    let binaryDirectory: URL
    let stateDirectory: URL

    init(
        binaryDirectory: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true),
        stateDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AppReturn/Session", isDirectory: true)
    ) {
        self.binaryDirectory = binaryDirectory
        self.stateDirectory = stateDirectory
    }

    var hasStoreSession: Bool {
        FileManager.default.fileExists(atPath: stateDirectory.appendingPathComponent("ipatool").path)
    }

    var signInLauncher: URL {
        binaryDirectory.deletingLastPathComponent().appendingPathComponent("Resources/Sign in.command")
    }

    func account() async throws -> StoreAccount? {
        let output = try await store(["auth", "info"], timeout: 15)
        if output.status != 0 {
            let message = output.storeError?.lowercased() ?? ""
            if message.contains("not found") || message.contains("could not be found") || message.contains("not authenticated") {
                return nil
            }
        }
        return try output.decode(StoreAccount.self, action: "Не удалось прочитать сессию Apple")
    }

    func signOut() async throws {
        let output = try await store(["auth", "revoke"], timeout: 15)
        try output.check("Не удалось выйти из Apple Account")
    }

    func purchases(page: Int) async throws -> PurchasePage {
        let output = try await store(["list-purchases", "--page", String(page), "--max-results", "100"], timeout: 120)
        return try output.decode(PurchasePage.self, action: "Не удалось загрузить покупки Apple")
    }

    func availableVersionCount(id: Int64, platform: String) async throws -> Int {
        // A numeric ID lets ipatool request versions through the account's redownload flow.
        // https://github.com/majd/ipatool/blob/v2.8.1/cmd/list_versions.go
        struct VersionList: Decodable { let externalVersionIdentifiers: [String] }
        let output = try await store(["list-versions", "--app-id", String(id), "--platform", platform], timeout: 120)
        let action = "Не удалось проверить App Store ID \(id)"
        try checkStoreApp(output, id: id, action: action)
        let versions = try output.decode(VersionList.self, action: action)
        return Set(versions.externalVersionIdentifiers.compactMap(Int64.init).filter { $0 > 0 }).count
    }

    func phones() async throws -> [Phone] {
        let output = try await run(.idevice_id, ["-l"], timeout: 8)
        try output.check("Не удалось проверить подключение USB")
        let ids = Set(output.text.split(whereSeparator: \.isNewline).map(String.init).filter(Self.isDeviceID))
        return await withTaskGroup(of: Phone.self) { group in
            for id in ids {
                group.addTask {
                    async let name = deviceValue(id, key: "DeviceName")
                    async let version = deviceValue(id, key: "ProductVersion")
                    async let model = deviceValue(id, key: "ProductType")
                    return await Phone(id: id, name: name ?? "iPhone / iPad", osVersion: version ?? "", productType: model ?? "")
                }
            }
            var result: [Phone] = []
            for await phone in group { result.append(phone) }
            return result.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        }
    }

    func apps(on phone: Phone) async throws -> [DeviceApp] {
        // Installation Proxy can return the purchase ID and version in iTunesMetadata.
        // https://github.com/libimobiledevice/libimobiledevice/blob/master/tools/idevicebackup2.c
        let fields = ["CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName",
                      "CFBundleShortVersionString", "iTunesStoreItemIdentifier", "iTunesMetadata"]
        let arguments = ["-u", phone.id, "list", "--user", "--xml"] + fields.flatMap { ["-a", $0] }
        let output = try await run(.ideviceinstaller, arguments, timeout: 20)
        try output.check("Не удалось прочитать приложения. Разблокируйте устройство и нажмите «Доверять» при запросе")
        guard let start = output.data.range(of: Data("<?xml".utf8)),
              let end = output.data.range(of: Data("</plist>".utf8), in: start.lowerBound..<output.data.endIndex) else {
            throw AppError.message("iPhone вернул список приложений в неизвестном формате.")
        }
        return try PropertyListDecoder().decode([DeviceApp].self, from: output.data[start.lowerBound..<end.upperBound])
    }

    func download(id: Int64, platform: String, version: StoreVersion? = nil, to file: URL) async throws {
        var arguments = [
            "download", "--app-id", String(id), "--platform", platform, "--output", file.path
        ]
        if let version { arguments += ["--external-version-id", String(version.id)] }
        let output = try await store(arguments, timeout: 60 * 45)
        let build = version.map { ", сборка \($0.id)" } ?? ""
        try checkStoreApp(output, id: id, action: "Не удалось скачать IPA для App Store ID \(id)\(build)")
        try Self.checkIPA(file)
    }

    private func checkStoreApp(_ output: ToolOutput, id: Int64, action: String) throws {
        if output.status != 0, output.storeError?.localizedCaseInsensitiveContains("license is required") == true {
            throw AppError.message("Apple не подтвердила лицензию этого аккаунта для App Store ID \(id). Проверьте Apple Account, с которого приложение было получено.")
        }
        try output.check(action)
    }

    func install(_ file: URL, on phone: Phone) async throws {
        try Self.checkIPA(file)
        let output = try await run(.ideviceinstaller, ["-u", phone.id, "install", file.path], timeout: 60 * 15)
        try output.check("iPhone отклонил установку")
        guard output.text.localizedCaseInsensitiveContains("Complete") else {
            throw AppError.message("iPhone не подтвердил установку. Обновите список приложений на устройстве.")
        }
    }

    private func deviceValue(_ id: String, key: String) async -> String? {
        let output = try? await run(.ideviceinfo, ["-u", id, "-k", key], timeout: 8)
        guard let output, output.status == 0 else { return nil }
        return output.text.trimmingCharacters(in: .whitespacesAndNewlines).nonempty
    }

    private func store(_ arguments: [String], timeout: Double) async throws -> ToolOutput {
        try await run(.ipatool, arguments + ["--non-interactive", "--format", "json"], timeout: timeout)
    }

    private func run(_ tool: Tool, _ arguments: [String], timeout: Double) async throws -> ToolOutput {
        let executable = binaryDirectory.appendingPathComponent(tool.rawValue)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AppError.message("В сборке отсутствует \(tool.rawValue). Откройте готовое приложение .app.")
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = arguments
                    process.currentDirectoryURL = FileManager.default.temporaryDirectory
                    var environment = ProcessInfo.processInfo.environment
                    environment["XDG_STATE_HOME"] = stateDirectory.path
                    process.environment = environment
                    let output = Pipe()
                    process.standardOutput = output
                    process.standardError = output
                    process.standardInput = FileHandle.nullDevice
                    try process.run()
                    let deadline = DispatchWorkItem {
                        if process.isRunning { process.terminate() }
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
                    defer { deadline.cancel() }
                    let bytes = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationReason == .exit else {
                        throw AppError.message("Команда \(tool.rawValue) прервалась. Проверьте подключение и повторите.")
                    }
                    continuation.resume(returning: ToolOutput(status: process.terminationStatus, data: bytes))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func checkIPA(_ file: URL) throws {
        let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard file.pathExtension.lowercased() == "ipa", properties.isRegularFile == true,
              let size = properties.fileSize, size > 22 else {
            throw AppError.message("Выберите действительный файл .ipa.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 4) == Data([0x50, 0x4B, 0x03, 0x04]) else {
            throw AppError.message("Файл .ipa повреждён или имеет другой формат.")
        }
    }

    private static func isDeviceID(_ value: String) -> Bool {
        (16...64).contains(value.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 45
        }
    }
}

private struct ToolOutput: Sendable {
    let status: Int32
    let data: Data
    var text: String { String(decoding: data, as: UTF8.self) }

    private var jsonLines: [Data] {
        data.split(separator: 10).reversed().filter { $0.first == 123 }.map(Data.init(_:))
    }

    var storeError: String? {
        struct Failure: Decodable { let error: String }
        return jsonLines.lazy.compactMap { try? JSONDecoder().decode(Failure.self, from: $0).error }.first
    }

    func decode<T: Decodable>(_ type: T.Type, action: String) throws -> T {
        try check(action)
        for line in jsonLines {
            if let value = try? JSONDecoder().decode(type, from: line) { return value }
        }
        throw AppError.message("\(action). Инструмент вернул неизвестный формат ответа.")
    }

    func check(_ action: String) throws {
        guard status == 0 else {
            let diagnostic = storeError ?? text.split(whereSeparator: \.isNewline).last.map(String.init)
            if let diagnostic { throw AppError.message("\(action). \(diagnostic.prefix(400))") }
            throw AppError.message("\(action). Код ошибки \(status).")
        }
    }
}

enum AppError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}
