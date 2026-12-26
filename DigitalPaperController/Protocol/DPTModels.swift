import Foundation

public struct DPTApiVersionResponse: Codable, Sendable {
    public let value: String
}

public struct DPTRegisterInfo: Codable, Sendable, Equatable {
    public let deviceColor: String?
    public let modelName: String?
    public let serialNumber: String?
    public let skuCode: String?

    enum CodingKeys: String, CodingKey {
        case deviceColor = "device_color"
        case modelName = "model_name"
        case serialNumber = "serial_number"
        case skuCode = "sku_code"
    }

    public init(deviceColor: String?, modelName: String?, serialNumber: String?, skuCode: String?) {
        self.deviceColor = deviceColor
        self.modelName = modelName
        self.serialNumber = serialNumber
        self.skuCode = skuCode
    }
}

public struct DPTNonceResponse: Codable, Sendable {
    public let nonce: String
}

public struct DPTFirmwareVersion: Codable, Sendable {
    public let modelName: String?
    public let value: String

    enum CodingKeys: String, CodingKey {
        case modelName = "model_name"
        case value
    }
}

public struct DPTBatteryStatus: Codable, Sendable {
    public let level: String?
    public let iconType: String?
    public let status: String?
    public let health: String?
    public let plugged: String?
    public let pen: String?

    enum CodingKeys: String, CodingKey {
        case level
        case iconType = "icon_type"
        case status
        case health
        case plugged
        case pen
    }

    public var levelInt: Int? {
        guard let level else { return nil }
        return Int(level)
    }

    public var isCharging: Bool {
        status == "charging" || iconType == "charging" || (plugged != nil && plugged != "not_plugged")
    }
}

public struct DPTStorageStatus: Codable, Sendable {
    public let available: String?
    public let capacity: String?

    public var availableBytes: Int64? {
        available.flatMap { Int64($0) }
    }

    public var capacityBytes: Int64? {
        capacity.flatMap { Int64($0) }
    }
}

public struct DPTCommonValue: Codable, Sendable {
    public let value: String

    public init(value: String) {
        self.value = value
    }
}

public struct DPTCurrentViewingResponse: Codable, Sendable {
    public let orientation: String?
    public let viewMode: String?
    public let views: [DPTViewingPane]?

    enum CodingKeys: String, CodingKey {
        case orientation
        case viewMode = "view_mode"
        case views
    }
}

public struct DPTViewingPane: Codable, Equatable, Sendable {
    public let entryId: String
    public let entryPath: String?
    public let title: String?
    public let totalPage: String?
    public let currentPage: String?
    public let position: String?
    public let displayMode: String?
    public let thumbnailCurrentPage: String?

    enum CodingKeys: String, CodingKey {
        case entryId = "entry_id"
        case entryPath = "entry_path"
        case title
        case totalPage = "total_page"
        case currentPage = "current_page"
        case position
        case displayMode = "display_mode"
        case thumbnailCurrentPage = "thumbnail_current_page"
    }

    public var currentPageInt: Int {
        max(1, Int(currentPage ?? "1") ?? 1)
    }

    public var totalPageInt: Int {
        max(1, Int(totalPage ?? "1") ?? 1)
    }

    public var displayName: String {
        if let path = entryPath, !path.isEmpty {
            return (path as NSString).lastPathComponent
        }
        if let title, !title.isEmpty {
            return title
        }
        return entryId
    }
}

public struct DPTDocumentListResponse: Codable, Sendable {
    public let count: Int?
    public let entryList: [DPTEntry]?

    enum CodingKeys: String, CodingKey {
        case count
        case entryList = "entry_list"
    }
}

public struct DPTEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String { entryId }

    public let entryId: String
    public let entryName: String
    public let entryPath: String
    public let entryType: String
    public let createdDate: String?
    public let modifiedDate: String?
    public let readingDate: String?
    public let mimeType: String?
    public let fileSize: String?
    public let documentType: String?
    public let author: String?
    public let title: String?
    public let totalPage: String?
    public let currentPage: String?
    public let parentFolderId: String?
    public let isNew: String?

    enum CodingKeys: String, CodingKey {
        case entryId = "entry_id"
        case entryName = "entry_name"
        case entryPath = "entry_path"
        case entryType = "entry_type"
        case createdDate = "created_date"
        case modifiedDate = "modified_date"
        case readingDate = "reading_date"
        case mimeType = "mime_type"
        case fileSize = "file_size"
        case documentType = "document_type"
        case author
        case title
        case totalPage = "total_page"
        case currentPage = "current_page"
        case parentFolderId = "parent_folder_id"
        case isNew = "is_new"
    }

    public var isDocument: Bool {
        entryType == "document"
    }

    public var isFolder: Bool {
        entryType == "folder"
    }

    public var currentPageInt: Int {
        max(1, Int(currentPage ?? "1") ?? 1)
    }

    public var totalPageInt: Int {
        max(1, Int(totalPage ?? "1") ?? 1)
    }

    public var fileSizeBytes: Int64 {
        Int64(fileSize ?? "0") ?? 0
    }

    public var folderDisplayPath: String {
        let dir = (entryPath as NSString).deletingLastPathComponent
        return dir.isEmpty ? "Document" : dir
    }
}

public struct DPTCreateDocumentResponse: Codable, Sendable {
    public let documentId: String

    enum CodingKeys: String, CodingKey {
        case documentId = "document_id"
    }
}

public struct DPTCreateFolderResponse: Codable, Sendable {
    public let folderId: String

    enum CodingKeys: String, CodingKey {
        case folderId = "folder_id"
    }
}

// MARK: - Wi-Fi Models

public struct DPTWifiState: Codable, Sendable, Equatable {
    public let ssid: String?
    public let security: String?
    public let state: String?
    public let frequencyBand: String?
    public let rssiLevel: String?

    enum CodingKeys: String, CodingKey {
        case ssid
        case security
        case state
        case frequencyBand = "frequency_band"
        case rssiLevel = "rssi_level"
    }

    public var decodedSSID: String {
        DPTWifiAccessPoint.decodeBase64SSID(ssid ?? "")
    }
}

public struct DPTWifiAPListResponse: Codable, Sendable {
    public let aplist: [DPTWifiAccessPoint]?
}

public struct DPTWifiAccessPoint: Codable, Identifiable, Equatable, Sendable {
    public var id: String { "\(decodedSSID)-\(security ?? "nonsec")" }

    public let ssid: String
    public let security: String?
    public let state: String?
    public let frequencyBand: String?
    public let rssiLevel: String?

    enum CodingKeys: String, CodingKey {
        case ssid
        case security
        case state
        case frequencyBand = "frequency_band"
        case rssiLevel = "rssi_level"
    }

    public var decodedSSID: String {
        Self.decodeBase64SSID(ssid)
    }

    public var requiresPassword: Bool {
        let sec = (security ?? "nonsec").lowercased()
        return sec != "nonsec" && sec != "none" && !sec.isEmpty
    }

    public var securityLabel: String {
        switch (security ?? "nonsec").lowercased() {
        case "nonsec", "none", "": return String(localized: "Open Network")
        case "psk": return "WPA/WPA2-PSK"
        case "eap": return String(localized: "WPA2 Enterprise (802.1X)")
        default: return security ?? ""
        }
    }

    public static func decodeBase64SSID(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if let data = Data(base64Encoded: raw),
           let str = String(data: data, encoding: .utf8),
           !str.isEmpty {
            return str
        }
        return raw
    }
}

public enum DPTStandbyTimeout: String, CaseIterable, Identifiable, Sendable {
    case fiveMinutes = "5"
    case tenMinutes = "10"
    case thirtyMinutes = "30"
    case sixtyMinutes = "60"
    case never = "never"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .fiveMinutes: return String(localized: "5 Minutes")
        case .tenMinutes: return String(localized: "10 Minutes")
        case .thirtyMinutes: return String(localized: "30 Minutes")
        case .sixtyMinutes: return String(localized: "60 Minutes")
        case .never: return String(localized: "Never (Recommended on USB)")
        }
    }
}

public enum ReadingDirection: String, CaseIterable, Identifiable, Sendable {
    case leftToRight = "ltr"
    case rightToLeft = "rtl"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .leftToRight: return String(localized: "Standard (Click/Tap Right for Next)")
        case .rightToLeft: return String(localized: "Manga / RTL (Click/Tap Left for Next)")
        }
    }
}

// MARK: - PDF Table of Contents & Power Control Models

public struct DPTTocItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let pageNumber: Int
    public let level: Int
    public let children: [DPTTocItem]?

    public init(id: UUID = UUID(), title: String, pageNumber: Int, level: Int, children: [DPTTocItem]? = nil) {
        self.id = id
        self.title = title
        self.pageNumber = pageNumber
        self.level = level
        self.children = children
    }
}

public enum DPTPowerAction: String, Identifiable, Sendable {
    case sleep
    case reboot
    case shutdown

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sleep: return String(localized: "Put Digital Paper to Sleep")
        case .reboot: return String(localized: "Restart Digital Paper")
        case .shutdown: return String(localized: "Shut Down Digital Paper")
        }
    }

    public var confirmationMessage: String {
        switch self {
        case .sleep:
            return String(localized: "Putting the device to sleep locks the E-Ink screen to save power. Press the physical power button on top of the device to wake it up later.")
        case .reboot:
            return String(localized: "The Digital Paper will restart immediately and reconnect automatically in about 30–45 seconds.")
        case .shutdown:
            return String(localized: "The Digital Paper will power off completely. Press and hold the top physical power button to turn it back on.")
        }
    }
}
