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

    public func updatingPage(_ newPage: Int, totalPages newTotal: Int? = nil) -> DPTViewingPane {
        let resolvedTotal = max(1, newTotal ?? totalPageInt)
        let bounded = min(max(1, newPage), resolvedTotal)
        return DPTViewingPane(
            entryId: entryId,
            entryPath: entryPath,
            title: title,
            totalPage: String(resolvedTotal),
            currentPage: String(bounded),
            position: position,
            displayMode: displayMode,
            thumbnailCurrentPage: String(bounded)
        )
    }

    public static func makeSinglePane(for entry: DPTEntry, page: Int, totalPages: Int) -> DPTViewingPane {
        let resolvedTotal = max(1, totalPages)
        let bounded = min(max(1, page), resolvedTotal)
        return DPTViewingPane(
            entryId: entry.entryId,
            entryPath: entry.entryPath,
            title: entry.title ?? entry.entryName,
            totalPage: String(resolvedTotal),
            currentPage: String(bounded),
            position: nil,
            displayMode: nil,
            thumbnailCurrentPage: String(bounded)
        )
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

    public func updatingReadingProgress(
        currentPage newPage: Int,
        totalPages newTotalPages: Int? = nil,
        readingDate newReadingDate: String? = nil
    ) -> DPTEntry {
        let resolvedTotal = max(1, newTotalPages ?? totalPageInt)
        let boundedPage = min(max(1, newPage), resolvedTotal)
        return DPTEntry(
            entryId: entryId,
            entryName: entryName,
            entryPath: entryPath,
            entryType: entryType,
            createdDate: createdDate,
            modifiedDate: modifiedDate,
            readingDate: newReadingDate ?? readingDate,
            mimeType: mimeType,
            fileSize: fileSize,
            documentType: documentType,
            author: author,
            title: title,
            totalPage: String(resolvedTotal),
            currentPage: String(boundedPage),
            parentFolderId: parentFolderId,
            isNew: "false"
        )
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

public struct DPTWifiAPConfiguration: Sendable, Equatable {
    public var ssid: String
    public var security: String
    public var password: String
    public var dhcp: Bool
    public var staticAddress: String
    public var networkMask: String
    public var gateway: String
    public var dns1: String
    public var dns2: String

    public init(
        ssid: String = "",
        security: String = "psk",
        password: String = "",
        dhcp: Bool = true,
        staticAddress: String = "",
        networkMask: String = "24",
        gateway: String = "",
        dns1: String = "",
        dns2: String = ""
    ) {
        self.ssid = ssid
        self.security = security
        self.password = password
        self.dhcp = dhcp
        self.staticAddress = staticAddress
        self.networkMask = networkMask
        self.gateway = gateway
        self.dns1 = dns1
        self.dns2 = dns2
    }

    public init(from existing: DPTWifiAccessPoint) {
        self.ssid = existing.decodedSSID
        self.security = existing.security ?? "psk"
        self.password = ""
        self.dhcp = existing.dhcp
        self.staticAddress = existing.staticAddress ?? ""
        self.networkMask = (existing.networkMask?.isEmpty == false) ? existing.networkMask! : "24"
        self.gateway = existing.gateway ?? ""
        self.dns1 = existing.dns1 ?? ""
        self.dns2 = existing.dns2 ?? ""
    }
}

public struct DPTWifiAccessPoint: Codable, Identifiable, Equatable, Sendable {
    public var id: String { "\(decodedSSID)-\(security ?? "nonsec")" }

    public let ssid: String
    public let security: String?
    public let state: String?
    public let frequencyBand: String?
    public let rssiLevel: String?
    public let dhcp: Bool
    public let staticAddress: String?
    public let gateway: String?
    public let networkMask: String?
    public let dns1: String?
    public let dns2: String?
    public let proxy: Bool

    enum CodingKeys: String, CodingKey {
        case ssid
        case security
        case state
        case frequencyBand = "frequency_band"
        case rssiLevel = "rssi_level"
        case dhcp
        case staticAddress = "static_address"
        case gateway
        case networkMask = "network_mask"
        case dns1
        case dns2
        case proxy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ssid = (try? c.decode(String.self, forKey: .ssid)) ?? ""
        self.security = try? c.decodeIfPresent(String.self, forKey: .security)
        self.state = try? c.decodeIfPresent(String.self, forKey: .state)
        self.frequencyBand = try? c.decodeIfPresent(String.self, forKey: .frequencyBand)
        self.rssiLevel = try? c.decodeIfPresent(String.self, forKey: .rssiLevel)
        self.dhcp = Self.decodeFlexibleBool(from: c, forKey: .dhcp, defaultValue: true)
        self.staticAddress = try? c.decodeIfPresent(String.self, forKey: .staticAddress)
        self.gateway = try? c.decodeIfPresent(String.self, forKey: .gateway)
        self.networkMask = try? c.decodeIfPresent(String.self, forKey: .networkMask)
        self.dns1 = try? c.decodeIfPresent(String.self, forKey: .dns1)
        self.dns2 = try? c.decodeIfPresent(String.self, forKey: .dns2)
        self.proxy = Self.decodeFlexibleBool(from: c, forKey: .proxy, defaultValue: false)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ssid, forKey: .ssid)
        try c.encodeIfPresent(security, forKey: .security)
        try c.encodeIfPresent(state, forKey: .state)
        try c.encodeIfPresent(frequencyBand, forKey: .frequencyBand)
        try c.encodeIfPresent(rssiLevel, forKey: .rssiLevel)
        try c.encode(dhcp ? "true" : "false", forKey: .dhcp)
        try c.encodeIfPresent(staticAddress, forKey: .staticAddress)
        try c.encodeIfPresent(gateway, forKey: .gateway)
        try c.encodeIfPresent(networkMask, forKey: .networkMask)
        try c.encodeIfPresent(dns1, forKey: .dns1)
        try c.encodeIfPresent(dns2, forKey: .dns2)
        try c.encode(proxy ? "true" : "false", forKey: .proxy)
    }

    private static func decodeFlexibleBool(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
        defaultValue: Bool
    ) -> Bool {
        if let str = try? container.decodeIfPresent(String.self, forKey: key) {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed == "true" || trimmed == "1" { return true }
            if trimmed == "false" || trimmed == "0" { return false }
        }
        if let flag = try? container.decodeIfPresent(Bool.self, forKey: key) {
            return flag
        }
        return defaultValue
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

    public var ipModeSummary: String {
        if dhcp {
            return "DHCP"
        }
        if let ip = staticAddress, !ip.isEmpty {
            return String(localized: "Static IP \(ip)")
        }
        return String(localized: "Static IP")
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
