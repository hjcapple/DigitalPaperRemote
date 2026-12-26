import Foundation

public enum DPTClientError: LocalizedError {
    case notConnected
    case invalidURL(String)
    case httpError(status: Int, path: String, message: String)
    case authenticationFailed(String)
    case pairingRequired(endpoint: DPTConnectionEndpoint, info: DPTRegisterInfo)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return String(localized: "Not connected to Sony Digital Paper")
        case .invalidURL(let url):
            return String(localized: "Invalid request URL: \(url)")
        case .httpError(let status, let path, let message):
            return String(localized: "Device API error (\(status)) [\(path)]: \(message)")
        case .authenticationFailed(let detail):
            return String(localized: "Authentication failed: \(detail)")
        case .pairingRequired(_, let info):
            return String(localized: "Detected \(info.modelName ?? "DPT") (\(info.serialNumber ?? "")); initial pairing is required.")
        }
    }
}

private final class DPTInsecureTLSDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

public actor DPTClient {
    public static let deviceHTTPPort: UInt16 = 8080
    public static let deviceHTTPSPort: UInt16 = 8443

    private let session: URLSession
    private let tlsDelegate = DPTInsecureTLSDelegate()

    private var endpoint: DPTConnectionEndpoint?
    private var credentials: DPTCredentials?
    private var sessionCookie: String?
    private var activeAuthTask: Task<Void, Error>?

    private var httpForwarder: LocalPortForwarder?
    private var httpsForwarder: LocalPortForwarder?

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config, delegate: tlsDelegate, delegateQueue: nil)
    }

    public func currentEndpoint() -> DPTConnectionEndpoint? {
        endpoint
    }

    public func activeCredentials() -> DPTCredentials? {
        credentials
    }

    public func disconnect() {
        httpForwarder?.stop()
        httpsForwarder?.stop()
        httpForwarder = nil
        httpsForwarder = nil
        endpoint = nil
        sessionCookie = nil
    }

    /// Probes whether `target` responds on HTTP `:8080` without requiring pairing credentials.
    public func probeEndpoint(_ target: DPTConnectionEndpoint) async -> DPTRegisterInfo? {
        let fw = LocalPortForwarder(remoteHost: target.host, remotePort: Self.deviceHTTPPort, bsdInterface: target.bsdInterface)
        guard let port = try? fw.start() else { return nil }
        defer { fw.stop() }

        guard let verURL = URL(string: "http://127.0.0.1:\(port)/api_version") else { return nil }
        var verReq = URLRequest(url: verURL, timeoutInterval: 4)
        verReq.setValue("digitalpaper.local:8080", forHTTPHeaderField: "Host")
        guard let (_, verResp) = try? await session.data(for: verReq),
              let httpVer = verResp as? HTTPURLResponse,
              httpVer.statusCode == 200 else {
            return nil
        }

        if let infoURL = URL(string: "http://127.0.0.1:\(port)/register/information") {
            var infoReq = URLRequest(url: infoURL, timeoutInterval: 4)
            infoReq.setValue("digitalpaper.local:8080", forHTTPHeaderField: "Host")
            if let (data, resp) = try? await session.data(for: infoReq),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let parsed = try? JSONDecoder().decode(DPTRegisterInfo.self, from: data) {
                return parsed
            }
        }

        return DPTRegisterInfo(deviceColor: nil, modelName: target.productName, serialNumber: target.usbSerialNumber, skuCode: nil)
    }

    /// Establishes local forwarders to the target endpoint, verifies `/api_version`, and authenticates with RSA-SHA256.
    /// Throws `DPTClientError.pairingRequired` if the device is reachable on `:8080` but unpaired / rejected on `:8443`.
    public func connect(
        to target: DPTConnectionEndpoint,
        explicitCredentials: DPTCredentials? = nil,
        customCredentialDir: String? = nil
    ) async throws -> DPTRegisterInfo {
        disconnect()

        let httpFw = LocalPortForwarder(remoteHost: target.host, remotePort: Self.deviceHTTPPort, bsdInterface: target.bsdInterface)
        let httpsFw = LocalPortForwarder(remoteHost: target.host, remotePort: Self.deviceHTTPSPort, bsdInterface: target.bsdInterface)
        _ = try httpFw.start()
        _ = try httpsFw.start()

        self.httpForwarder = httpFw
        self.httpsForwarder = httpsFw
        self.endpoint = target

        do {
            // 1. Verify HTTP :8080 reachability first
            _ = try await getApiVersion()
            let regInfo = (try? await getRegisterInfo()) ?? DPTRegisterInfo(
                deviceColor: nil,
                modelName: target.productName,
                serialNumber: target.usbSerialNumber,
                skuCode: nil
            )

            // 2. Locate credentials
            let serialHint = regInfo.serialNumber ?? target.usbSerialNumber
            guard let cred = explicitCredentials ?? DPTAuthStore.bestCredentials(matchingSerial: serialHint, customDirectory: customCredentialDir) else {
                disconnect()
                throw DPTClientError.pairingRequired(endpoint: target, info: regInfo)
            }

            // 3. Authenticate over HTTPS :8443
            self.credentials = cred
            do {
                try await authenticate(with: cred)
            } catch {
                disconnect()
                throw DPTClientError.pairingRequired(endpoint: target, info: regInfo)
            }

            return regInfo
        } catch {
            disconnect()
            throw error
        }
    }

    public func authenticate(with cred: DPTCredentials) async throws {
        if let existingTask = activeAuthTask {
            try await existingTask.value
            return
        }

        let task = Task<Void, Error> {
            defer { self.clearActiveAuthTask() }
            try await self.performAuthentication(with: cred)
        }
        self.activeAuthTask = task
        try await task.value
    }

    private func clearActiveAuthTask() {
        self.activeAuthTask = nil
    }

    private func performAuthentication(with cred: DPTCredentials) async throws {
        let (nonceData, nonceResp) = try await rawRequest(
            useHTTPS: true,
            method: "GET",
            path: "/auth/nonce/\(cred.clientId)",
            body: nil,
            contentType: nil,
            allowReauth: false
        )
        guard nonceResp.statusCode == 200 else {
            throw DPTClientError.authenticationFailed("Failed to obtain nonce (HTTP \(nonceResp.statusCode))")
        }

        let nonceObj = try JSONDecoder().decode(DPTNonceResponse.self, from: nonceData)
        let signed = try DPTAuthStore.signNonce(nonceObj.nonce, privateKeyPEM: cred.privateKeyPEM)

        let authBody = try JSONSerialization.data(withJSONObject: [
            "client_id": cred.clientId,
            "nonce_signed": signed
        ])

        let (_, authResp) = try await rawRequest(
            useHTTPS: true,
            method: "PUT",
            path: "/auth",
            body: authBody,
            contentType: "application/json",
            allowReauth: false
        )

        guard authResp.statusCode == 204 || authResp.statusCode == 200 else {
            throw DPTClientError.authenticationFailed("PUT /auth returned status \(authResp.statusCode)")
        }

        if let cookieHeader = extractCookieHeader(from: authResp) {
            self.sessionCookie = cookieHeader
        }
    }

    // MARK: - Device Initialization & System Settings

    /// Completes initial setup (`initialized_flag = "initialized"` + clock sync) so even a brand-new or factory-reset DPT
    /// exits the "Connect to Digital Paper App" screen without needing the official app or touch screen.
    public func ensureInitializedAndSyncClock() async throws {
        try? await syncDateTime()
        if let (data, _) = try? await checkedRequest(useHTTPS: true, method: "GET", path: "/system/configs/initialized_flag"),
           let current = try? JSONDecoder().decode(DPTCommonValue.self, from: data),
           current.value == "initialized" {
            return
        }
        let body = try JSONEncoder().encode(DPTCommonValue(value: "initialized"))
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/system/configs/initialized_flag", body: body)
    }

    public func getApiVersion() async throws -> String {
        let (data, _) = try await checkedRequest(useHTTPS: false, method: "GET", path: "/api_version")
        return try JSONDecoder().decode(DPTApiVersionResponse.self, from: data).value
    }

    public func getRegisterInfo() async throws -> DPTRegisterInfo {
        let (data, _) = try await checkedRequest(useHTTPS: false, method: "GET", path: "/register/information")
        return try JSONDecoder().decode(DPTRegisterInfo.self, from: data)
    }

    public func ping() async -> Bool {
        guard let (_, resp) = try? await rawRequest(useHTTPS: true, method: "GET", path: "/ping", body: nil, contentType: nil, allowReauth: true) else {
            return false
        }
        return (200..<300).contains(resp.statusCode)
    }

    public func getFirmwareVersion() async throws -> DPTFirmwareVersion {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/status/firmware_version")
        return try JSONDecoder().decode(DPTFirmwareVersion.self, from: data)
    }

    public func getBatteryStatus() async throws -> DPTBatteryStatus {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/status/battery")
        return try JSONDecoder().decode(DPTBatteryStatus.self, from: data)
    }

    public func getStorageStatus() async throws -> DPTStorageStatus {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/status/storage")
        return try JSONDecoder().decode(DPTStorageStatus.self, from: data)
    }

    public func getStandbyTimeout() async throws -> String {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/configs/timeout_to_standby")
        return try JSONDecoder().decode(DPTCommonValue.self, from: data).value
    }

    public func setStandbyTimeout(_ value: String) async throws {
        let body = try JSONEncoder().encode(DPTCommonValue(value: value))
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/system/configs/timeout_to_standby", body: body)
    }

    public func getOwner() async throws -> String {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/configs/owner")
        return try JSONDecoder().decode(DPTCommonValue.self, from: data).value
    }

    public func setOwner(_ owner: String) async throws {
        let body = try JSONEncoder().encode(DPTCommonValue(value: owner))
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/system/configs/owner", body: body)
    }

    public func syncDateTime() async throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let nowISO = formatter.string(from: Date())
        let body = try JSONEncoder().encode(DPTCommonValue(value: nowISO))
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/system/configs/datetime", body: body)
    }

    // MARK: - Standalone Wi-Fi Management APIs

    public func getWifiEnabled() async throws -> Bool {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/configs/wifi")
        let val = try JSONDecoder().decode(DPTCommonValue.self, from: data).value
        return val.lowercased() == "on"
    }

    public func setWifiEnabled(_ enabled: Bool) async throws {
        let body = try JSONEncoder().encode(DPTCommonValue(value: enabled ? "on" : "off"))
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/system/configs/wifi", body: body)
    }

    public func getWifiState() async throws -> DPTWifiState {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/status/wifi_state")
        return try JSONDecoder().decode(DPTWifiState.self, from: data)
    }

    public func listRegisteredWifiAPs() async throws -> [DPTWifiAccessPoint] {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/system/configs/wifi_accesspoints")
        return try JSONDecoder().decode(DPTWifiAPListResponse.self, from: data).aplist ?? []
    }

    public func scanWifiAPs() async throws -> [DPTWifiAccessPoint] {
        let (data, _) = try await checkedRequest(
            useHTTPS: true,
            method: "POST",
            path: "/system/controls/wifi_accesspoints/scan",
            timeout: 30
        )
        return try JSONDecoder().decode(DPTWifiAPListResponse.self, from: data).aplist ?? []
    }

    public func registerWifiAP(ssid: String, security: String, password: String) async throws {
        try await registerOrUpdateWifiAP(
            DPTWifiAPConfiguration(ssid: ssid, security: security, password: password)
        )
    }

    /// Registers a new Wi-Fi network or updates an existing saved Wi-Fi network on Digital Paper.
    /// Per Sony's `/system/controls/wifi_accesspoints/register` specification, passing an empty `password` (`""`)
    /// when updating an already-registered `(ssid, security)` preserves its existing saved password unchanged.
    public func registerOrUpdateWifiAP(_ config: DPTWifiAPConfiguration) async throws {
        let cleanSSID = config.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        let b64SSID = (cleanSSID.data(using: .utf8) ?? Data()).base64EncodedString()
        var payload: [String: String] = [
            "ssid": b64SSID,
            "security": config.security,
            "dhcp": config.dhcp ? "true" : "false",
            "static_address": config.dhcp ? "" : config.staticAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            "gateway": config.dhcp ? "" : config.gateway.trimmingCharacters(in: .whitespacesAndNewlines),
            "network_mask": config.dhcp ? "" : Self.normalizePrefixLength(config.networkMask),
            "dns1": config.dhcp ? "" : config.dns1.trimmingCharacters(in: .whitespacesAndNewlines),
            "dns2": config.dhcp ? "" : config.dns2.trimmingCharacters(in: .whitespacesAndNewlines),
            "proxy": "false"
        ]
        if config.security != "nonsec" {
            payload["passwd"] = config.password
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await checkedRequest(
            useHTTPS: true,
            method: "PUT",
            path: "/system/controls/wifi_accesspoints/register",
            body: body,
            timeout: 25
        )
    }

    public func deleteWifiAP(ssid: String, rawBase64SSID: String? = nil, security: String) async throws {
        let encodedSSID = Self.encodeURIComponent(ssid)
        do {
            _ = try await checkedRequest(
                useHTTPS: true,
                method: "DELETE",
                path: "/system/configs/wifi_accesspoints/\(encodedSSID)/\(security)"
            )
        } catch let DPTClientError.httpError(status, _, _) where status == 404 {
            if let raw = rawBase64SSID, !raw.isEmpty, raw != ssid {
                let encodedRaw = Self.encodeURIComponent(raw)
                _ = try await checkedRequest(
                    useHTTPS: true,
                    method: "DELETE",
                    path: "/system/configs/wifi_accesspoints/\(encodedRaw)/\(security)"
                )
                return
            }
            throw DPTClientError.httpError(status: 404, path: "/system/configs/wifi_accesspoints/\(encodedSSID)/\(security)", message: "Not Found")
        }
    }

    private static func encodeURIComponent(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Accepts either a CIDR prefix length (`"24"`) or a dotted IPv4 subnet mask (`"255.255.255.0"`) and returns `"0"`..`"32"`.
    private static func normalizePrefixLength(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = Int(trimmed), (0...32).contains(prefix) {
            return String(prefix)
        }
        let parts = trimmed.split(separator: ".").compactMap { UInt8($0) }
        if parts.count == 4 {
            let mask = (UInt32(parts[0]) << 24) | (UInt32(parts[1]) << 16) | (UInt32(parts[2]) << 8) | UInt32(parts[3])
            let leadingOnes = (~mask).leadingZeroBitCount
            return String(min(32, max(0, leadingOnes)))
        }
        return trimmed.isEmpty ? "24" : trimmed
    }

    // MARK: - Remote Power Control APIs

    public func executePowerAction(_ action: DPTPowerAction) async throws {
        let path: String
        switch action {
        case .sleep:
            path = "/system/controls/sleep"
        case .reboot:
            path = "/system/controls/reboot"
        case .shutdown:
            path = "/system/controls/shutdown"
        }

        do {
            let emptyJSON = try JSONSerialization.data(withJSONObject: [String: String]())
            _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: path, body: emptyJSON, timeout: 10)
        } catch let err as URLError where (action == .reboot || action == .shutdown) &&
            (err.code == .networkConnectionLost || err.code == .cannotConnectToHost || err.code == .timedOut) {
            // Expected when the device immediately tears down USB/Wi-Fi during reboot or shutdown
            return
        }
    }

    // MARK: - Viewer & Document APIs

    public func getCurrentViewing() async throws -> DPTCurrentViewingResponse {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/viewer/status/current_viewing")
        if data.isEmpty {
            return DPTCurrentViewingResponse(orientation: nil, viewMode: nil, views: [])
        }
        return try JSONDecoder().decode(DPTCurrentViewingResponse.self, from: data)
    }

    public func openDocument(documentId: String, page: Int? = nil) async throws {
        var payload: [String: String] = ["document_id": documentId]
        if let page {
            payload["page"] = String(max(1, page))
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/viewer/controls/open2", body: body)
    }

    public func listAllEntries() async throws -> [DPTEntry] {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/documents2?entry_type=all")
        let decoded = try JSONDecoder().decode(DPTDocumentListResponse.self, from: data)
        return decoded.entryList ?? []
    }

    public func createFolder(name: String, parentFolderId: String = "root") async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: [
            "folder_name": name,
            "parent_folder_id": parentFolderId
        ])
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "POST", path: "/folders2", body: body)
        return try JSONDecoder().decode(DPTCreateFolderResponse.self, from: data).folderId
    }

    public func renameOrMoveFolder(folderId: String, newName: String? = nil, newParentFolderId: String? = nil) async throws {
        var payload: [String: String] = [:]
        if let newName, !newName.isEmpty {
            payload["folder_name"] = newName
        }
        if let newParentFolderId, !newParentFolderId.isEmpty {
            payload["parent_folder_id"] = newParentFolderId
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/folders2/\(folderId)", body: body)
    }

    public func deleteFolder(folderId: String) async throws {
        _ = try await checkedRequest(useHTTPS: true, method: "DELETE", path: "/folders/\(folderId)")
    }

    public func renameOrMoveDocument(documentId: String, newFileName: String? = nil, newParentFolderId: String? = nil) async throws {
        var payload: [String: String] = [:]
        if let newFileName, !newFileName.isEmpty {
            payload["file_name"] = newFileName
        }
        if let newParentFolderId, !newParentFolderId.isEmpty {
            payload["parent_folder_id"] = newParentFolderId
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/documents2/\(documentId)", body: body)
    }

    public func takeScreenshotJPEG() async throws -> Data {
        let (data, _) = try await checkedRequest(
            useHTTPS: true,
            method: "GET",
            path: "/system/controls/screen_shot2?query=jpeg",
            timeout: 20
        )
        return data
    }

    public func takeScreenshotPNG() async throws -> Data {
        let (data, _) = try await checkedRequest(
            useHTTPS: true,
            method: "GET",
            path: "/system/controls/screen_shot",
            timeout: 25
        )
        return data
    }

    public func downloadDocumentPDF(documentId: String) async throws -> Data {
        let (data, _) = try await checkedRequest(
            useHTTPS: true,
            method: "GET",
            path: "/documents/\(documentId)/file",
            timeout: 60
        )
        return data
    }

    public func deleteDocument(documentId: String) async throws {
        _ = try await checkedRequest(
            useHTTPS: true,
            method: "DELETE",
            path: "/documents/\(documentId)"
        )
    }

    public func uploadPDF(fileURL: URL, preferredParentFolderId: String? = nil) async throws -> String {
        let pdfData = try Data(contentsOf: fileURL)
        let entries = try await listAllEntries()
        let parentFolderId: String
        if let preferred = preferredParentFolderId, !preferred.isEmpty {
            parentFolderId = preferred
        } else {
            parentFolderId = try await ensureReceivedFolder(existingEntries: entries)
        }

        let existingNamesInFolder = Set(
            entries
                .filter { $0.parentFolderId == parentFolderId }
                .map { $0.entryName }
        )

        let origName = fileURL.lastPathComponent
        let baseName = (origName as NSString).deletingPathExtension
        let ext = (origName as NSString).pathExtension.isEmpty ? "pdf" : (origName as NSString).pathExtension
        var chosenName = "\(baseName).\(ext)"
        var counter = 1
        while existingNamesInFolder.contains(chosenName) {
            chosenName = "\(baseName) (\(counter)).\(ext)"
            counter += 1
        }

        let regPayload = try JSONSerialization.data(withJSONObject: [
            "file_name": chosenName,
            "parent_folder_id": parentFolderId,
            "document_source": ""
        ])
        let (regData, _) = try await checkedRequest(
            useHTTPS: true,
            method: "POST",
            path: "/documents2",
            body: regPayload
        )
        let created = try JSONDecoder().decode(DPTCreateDocumentResponse.self, from: regData)

        let boundary = "Boundary-\(UUID().uuidString)"
        let multipart = buildMultipartBody(boundary: boundary, fileName: chosenName, pdfData: pdfData)

        _ = try await checkedRequest(
            useHTTPS: true,
            method: "PUT",
            path: "/documents/\(created.documentId)/file",
            body: multipart,
            contentType: "multipart/form-data; boundary=\(boundary)",
            timeout: 120
        )

        _ = DPTPDFTocExtractor.storeCachedPDF(data: pdfData, documentId: created.documentId, modifiedDate: nil)
        return created.documentId
    }

    // MARK: - Internal Request Plumbing

    private func ensureReceivedFolder(existingEntries: [DPTEntry]) async throws -> String {
        if let received = existingEntries.first(where: {
            $0.isFolder && ($0.entryPath == "Document/Received" || $0.entryPath == "Document/Received/")
        }) {
            return received.entryId
        }
        if let folderId = try? await createFolder(name: "Received", parentFolderId: "root") {
            return folderId
        }
        return "root"
    }

    private func buildMultipartBody(boundary: String, fileName: String, pdfData: Data) -> Data {
        var body = Data()
        let safeFileName = fileName.replacingOccurrences(of: "\"", with: "_")
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/pdf\r\n\r\n".data(using: .utf8)!)
        body.append(pdfData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        return body
    }

    private func checkedRequest(
        useHTTPS: Bool,
        method: String,
        path: String,
        body: Data? = nil,
        contentType: String? = "application/json",
        timeout: TimeInterval = 15
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await rawRequest(
            useHTTPS: useHTTPS,
            method: method,
            path: path,
            body: body,
            contentType: body != nil ? contentType : nil,
            timeout: timeout,
            allowReauth: useHTTPS
        )
        guard (200..<300).contains(resp.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: resp.statusCode)
            throw DPTClientError.httpError(status: resp.statusCode, path: path, message: msg)
        }
        return (data, resp)
    }

    private func rawRequest(
        useHTTPS: Bool,
        method: String,
        path: String,
        body: Data?,
        contentType: String?,
        timeout: TimeInterval = 15,
        allowReauth: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        let port: UInt16
        if useHTTPS {
            guard let fw = httpsForwarder, fw.localPort > 0 else { throw DPTClientError.notConnected }
            port = fw.localPort
        } else {
            guard let fw = httpForwarder, fw.localPort > 0 else { throw DPTClientError.notConnected }
            port = fw.localPort
        }

        let scheme = useHTTPS ? "https" : "http"
        let urlStr = "\(scheme)://127.0.0.1:\(port)\(path)"
        guard let url = URL(string: urlStr) else {
            throw DPTClientError.invalidURL(urlStr)
        }

        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("digitalpaper.local:\(useHTTPS ? Self.deviceHTTPSPort : Self.deviceHTTPPort)", forHTTPHeaderField: "Host")
        if let contentType {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if useHTTPS, let cookie = sessionCookie {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        req.httpBody = body

        let (data, urlResp) = try await session.data(for: req)
        guard let httpResp = urlResp as? HTTPURLResponse else {
            throw DPTClientError.notConnected
        }

        if allowReauth, httpResp.statusCode == 401, let cred = credentials {
            try await authenticate(with: cred)
            return try await rawRequest(
                useHTTPS: useHTTPS,
                method: method,
                path: path,
                body: body,
                contentType: contentType,
                timeout: timeout,
                allowReauth: false
            )
        }

        return (data, httpResp)
    }

    private func extractCookieHeader(from response: HTTPURLResponse) -> String? {
        if let headerFields = response.allHeaderFields as? [String: String],
           let url = URL(string: "https://digitalpaper.local/") {
            let parsed = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
            if !parsed.isEmpty {
                return parsed.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }
        var cookies: [String] = []
        for (k, v) in response.allHeaderFields {
            if String(describing: k).caseInsensitiveCompare("Set-Cookie") == .orderedSame {
                let raw = String(describing: v)
                for part in raw.components(separatedBy: "\n") {
                    if let firstPair = part.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines),
                       firstPair.contains("=") {
                        cookies.append(firstPair)
                    }
                }
            }
        }
        return cookies.isEmpty ? nil : cookies.joined(separator: "; ")
    }
}
