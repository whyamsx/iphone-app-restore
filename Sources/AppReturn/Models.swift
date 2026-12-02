import Foundation

struct Phone: Identifiable, Hashable {
    let id: String
    let name: String
    let osVersion: String
    let productType: String

    var platform: String { productType.hasPrefix("iPad") ? "ipad" : "iphone" }
}

struct StoreAccount: Decodable, Equatable {
    let email: String
}

struct StorePurchase: Decodable, Identifiable {
    let id: Int64
    let bundleID: String
    let name: String
    let version: String
    let purchaseDate: String?
    let platforms: [String]?

    var isMobile: Bool {
        guard let platforms, !platforms.isEmpty else { return true }
        return platforms.contains { ["iphone", "ipad", "unknown"].contains($0) }
    }
}

struct PurchasePage: Decodable {
    let count: Int
    let totalCount: Int
    let page: Int
    let apps: [StorePurchase]
}

struct StoreAppMetadata: Decodable {
    let itemID: Int64?
    let versionID: Int64?
    let bundleID: String?
    let name: String?
    let version: String?

    enum CodingKeys: String, CodingKey {
        case itemID = "itemId"
        case versionID = "softwareVersionExternalIdentifier"
        case bundleID = "softwareVersionBundleId"
        case name = "itemName"
        case version = "bundleShortVersionString"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        itemID = values.positiveInteger(forKey: .itemID)
        versionID = values.positiveInteger(forKey: .versionID)
        bundleID = (try? values.decode(String.self, forKey: .bundleID))?.nonempty
        name = (try? values.decode(String.self, forKey: .name))?.nonempty
        version = (try? values.decode(String.self, forKey: .version))?.nonempty
    }

    static func read(_ value: Any?, forBundleID bundleID: String) -> Self? {
        let data: Data?
        if let encoded = value as? Data {
            data = encoded
        } else if let dictionary = value as? [String: Any] {
            data = try? PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        } else {
            return nil
        }
        guard let data, data.count <= 4 * 1024 * 1024,
              let metadata = try? PropertyListDecoder().decode(Self.self, from: data),
              metadata.matches(bundleID: bundleID) else { return nil }
        return metadata
    }

    func matches(bundleID: String) -> Bool { self.bundleID == nil || self.bundleID == bundleID }
}

private extension KeyedDecodingContainer {
    func positiveInteger(forKey key: Key) -> Int64? {
        let value = (try? decode(Int64.self, forKey: key))
            ?? (try? decode(String.self, forKey: key)).flatMap(Int64.init)
        return value.flatMap { $0 > 0 ? $0 : nil }
    }
}

struct DeviceApp: Decodable {
    let bundleID: String
    let displayName: String?
    let bundleName: String?
    let version: String?
    let itemID: Int64?
    let storeMetadata: StoreAppMetadata?

    enum CodingKeys: String, CodingKey {
        case bundleID = "CFBundleIdentifier"
        case displayName = "CFBundleDisplayName"
        case bundleName = "CFBundleName"
        case version = "CFBundleShortVersionString"
        case itemID = "iTunesStoreItemIdentifier"
        case storeMetadata = "iTunesMetadata"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bundleID = try values.decode(String.self, forKey: .bundleID)
        displayName = try? values.decode(String.self, forKey: .displayName)
        bundleName = try? values.decode(String.self, forKey: .bundleName)
        version = try? values.decode(String.self, forKey: .version)
        if let metadata = try? values.decode(StoreAppMetadata.self, forKey: .storeMetadata),
           metadata.matches(bundleID: bundleID) {
            storeMetadata = metadata
        } else {
            storeMetadata = StoreAppMetadata.read(try? values.decode(Data.self, forKey: .storeMetadata), forBundleID: bundleID)
        }
        itemID = storeMetadata?.itemID ?? values.positiveInteger(forKey: .itemID)
    }
}

struct CatalogEntry: Identifiable, Equatable {
    let id: String
    let name: String
    let bundleID: String
    let storeID: Int64?
    let version: String?
    let date: Date?
    var storeVersion: StoreVersion? = nil
    var deviceSearchResult = false

    func matches(_ query: String) -> Bool {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let identifier = Self.numericID(search) { return identifier == storeID }
        return search.isEmpty || [name, bundleID, storeID.map(String.init) ?? ""].contains {
            $0.localizedStandardContains(search)
        }
    }

    static func numericID(_ input: String) -> Int64? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = positiveID(value) { return number }
        if value.hasPrefix("id"), let number = positiveID(String(value.dropFirst(2))) { return number }
        guard let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
              ["apps.apple.com", "itunes.apple.com"].contains(url.host?.lowercased() ?? ""),
              let last = url.path.split(separator: "/").last, last.hasPrefix("id") else { return nil }
        return positiveID(String(last.dropFirst(2)))
    }

    private static func positiveID(_ value: String) -> Int64? {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int64(value), number > 0 else { return nil }
        return number
    }
}

struct StoreVersion: Equatable {
    let id: Int64
    let name: String?
}

struct PhoneBackup: Identifiable {
    let id: URL
    let phoneID: String?
    let name: String
    let date: Date?
    let apps: [CatalogEntry]

    func belongs(to phone: Phone) -> Bool {
        func normalized(_ id: String) -> String { id.lowercased().replacingOccurrences(of: "-", with: "") }
        guard let phoneID else { return false }
        return normalized(phoneID) == normalized(phone.id)
    }
}

extension String {
    var nonempty: String? { isEmpty ? nil : self }
}
