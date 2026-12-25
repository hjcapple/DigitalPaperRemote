import Foundation

public enum DPTClientError: LocalizedError {
    case notConnected
    case invalidURL(String)
    case httpError(status: Int, path: String, message: String)
    case authenticationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "尚未连接到索尼电子纸设备"
        case .invalidURL(let url):
            return "无效的请求地址: \(url)"
        case .httpError(let status, let path, let message):
            return "设备接口返回错误 (\(status)) [\(path)]: \(message)"
        case .authenticationFailed(let detail):
            return "设备身份认证失败: \(detail)"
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

    private var httpForwarder: LocalPortForwarder?
    private var httpsForwarder: LocalPortForwarder?

    public init() {
        let config = URLSessionConfiguration.ephemeral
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

    public func disconnect() {
        httpForwarder?.stop()
        httpsForwarder?.stop()
        httpForwarder = nil
        httpsForwarder = nil
        endpoint = nil
        sessionCookie = nil
    }

    /// Establishes local forwarders to the target endpoint, verifies `/api_version`, and authenticates with RSA-SHA256.
    public func connect(to target: DPTConnectionEndpoint, customCredentialDir: String? = nil) async throws -> DPTRegisterInfo {
        disconnect()

        let httpFw = LocalPortForwarder(remoteHost: target.host, remotePort: Self.deviceHTTPPort, bsdInterface: target.bsdInterface)
        let httpsFw = LocalPortForwarder(remoteHost: target.host, remotePort: Self.deviceHTTPSPort, bsdInterface: target.bsdInterface)
        _ = try httpFw.start()
        _ = try httpsFw.start()

        self.httpForwarder = httpFw
        self.httpsForwarder = httpsFw
        self.endpoint = target

        do {
            // Verify HTTP reachability & fetch serial number info
            _ = try await getApiVersion()
            let regInfo = (try? await getRegisterInfo()) ?? DPTRegisterInfo(
                deviceColor: nil,
                modelName: target.productName,
                serialNumber: target.usbSerialNumber,
                skuCode: nil
            )

            let serialHint = regInfo.serialNumber ?? target.usbSerialNumber
            guard let cred = DPTAuthStore.bestCredentials(matchingSerial: serialHint, customDirectory: customCredentialDir) else {
                throw DPTAuthError.credentialsNotFound
            }
            self.credentials = cred
            try await authenticate(with: cred)
            return regInfo
        } catch {
            disconnect()
            throw error
        }
    }

    public func authenticate(with cred: DPTCredentials) async throws {
        let (nonceData, nonceResp) = try await rawRequest(
            useHTTPS: true,
            method: "GET",
            path: "/auth/nonce/\(cred.clientId)",
            body: nil,
            contentType: nil,
            allowReauth: false
        )
        guard nonceResp.statusCode == 200 else {
            throw DPTClientError.authenticationFailed("获取 Nonce 失败 (HTTP \(nonceResp.statusCode))")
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
            throw DPTClientError.authenticationFailed("PUT /auth 返回状态码 \(authResp.statusCode)")
        }

        if let cookieHeader = extractCookieHeader(from: authResp) {
            self.sessionCookie = cookieHeader
        }
    }

    // MARK: - Device & Viewer Control APIs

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

    public func syncDateTime() async throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let nowISO = formatter.string(from: Date())
        let body = try JSONEncoder().encode(DPTCommonValue(value: nowISO))
        _ = try await checkedRequest(useHTTPS: true, method: "PUT", path: "/system/configs/datetime", body: body)
    }

    /// Queries the currently open document(s), page numbers, orientation, and view mode on the E-Ink screen.
    public func getCurrentViewing() async throws -> DPTCurrentViewingResponse {
        let (data, _) = try await checkedRequest(useHTTPS: true, method: "GET", path: "/viewer/status/current_viewing")
        if data.isEmpty {
            return DPTCurrentViewingResponse(orientation: nil, viewMode: nil, views: [])
        }
        return try JSONDecoder().decode(DPTCurrentViewingResponse.self, from: data)
    }

    /// Opens a document on the Sony Digital Paper (or turns an already-open document to `page`).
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

    /// Captures a fast JPEG frame of the current E-Ink screen (`GET /system/controls/screen_shot2?query=jpeg`).
    public func takeScreenshotJPEG() async throws -> Data {
        let (data, _) = try await checkedRequest(
            useHTTPS: true,
            method: "GET",
            path: "/system/controls/screen_shot2?query=jpeg",
            timeout: 20
        )
        return data
    }

    /// Captures a full lossless 1650x2200 PNG screenshot (`GET /system/controls/screen_shot`).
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

    /// Uploads a local PDF file into `Document/Received` (or root `Document` if needed) and returns the new `document_id`.
    public func uploadPDF(fileURL: URL) async throws -> String {
        let pdfData = try Data(contentsOf: fileURL)
        let entries = try await listAllEntries()
        let parentFolderId = try await ensureReceivedFolder(existingEntries: entries)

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

        return created.documentId
    }

    // MARK: - Internal Request Plumbing

    private func ensureReceivedFolder(existingEntries: [DPTEntry]) async throws -> String {
        if let received = existingEntries.first(where: {
            $0.isFolder && ($0.entryPath == "Document/Received" || $0.entryPath == "Document/Received/")
        }) {
            return received.entryId
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "folder_name": "Received",
            "parent_folder_id": "root"
        ])
        if let (data, _) = try? await checkedRequest(useHTTPS: true, method: "POST", path: "/folders2", body: body),
           let created = try? JSONDecoder().decode(DPTCreateFolderResponse.self, from: data) {
            return created.folderId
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
