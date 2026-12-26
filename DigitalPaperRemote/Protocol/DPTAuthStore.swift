import Foundation
import Security

public struct DPTCredentials: Sendable, Equatable {
    public let clientId: String
    public let privateKeyPEM: String
    public let publicKeyPEM: String?
    public let serverCertPEM: String?
    public let workspaceSerial: String?
    public let sourcePath: String
    public let isStandaloneStore: Bool

    public init(
        clientId: String,
        privateKeyPEM: String,
        publicKeyPEM: String? = nil,
        serverCertPEM: String? = nil,
        workspaceSerial: String?,
        sourcePath: String,
        isStandaloneStore: Bool = false
    ) {
        self.clientId = clientId
        self.privateKeyPEM = privateKeyPEM
        self.publicKeyPEM = publicKeyPEM
        self.serverCertPEM = serverCertPEM
        self.workspaceSerial = workspaceSerial
        self.sourcePath = sourcePath
        self.isStandaloneStore = isStandaloneStore
    }

    public var displayPath: String {
        (sourcePath as NSString).abbreviatingWithTildeInPath
    }
}

public struct DPTKeyBackupBundle: Codable, Sendable {
    public let formatVersion: Int
    public let exportedAt: String
    public let deviceSerial: String?
    public let clientId: String
    public let privateKeyPEM: String
    public let publicKeyPEM: String?
    public let serverCertPEM: String?
}

public enum DPTAuthError: LocalizedError {
    case credentialsNotFound
    case invalidPrivateKey(String)
    case keyGenerationFailed(String)
    case signingFailed(String)
    case backupImportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .credentialsNotFound:
            return String(localized: "No pairing key found for this Digital Paper. Please start PIN pairing or import a .dptkey backup file.")
        case .invalidPrivateKey(let detail):
            return String(localized: "Failed to parse RSA private key: \(detail)")
        case .keyGenerationFailed(let detail):
            return String(localized: "Failed to generate RSA-2048 keypair: \(detail)")
        case .signingFailed(let detail):
            return String(localized: "RSA-SHA256 signing failed: \(detail)")
        case .backupImportFailed(let detail):
            return String(localized: "Failed to import pairing key: \(detail)")
        }
    }
}

public enum DPTAuthStore {
    private static var applicationSupportBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// Primary standalone credential store owned exclusively by DigitalPaperRemote (works on both macOS and iOS).
    public static var standaloneStoreRoot: URL {
        applicationSupportBase.appendingPathComponent("DigitalPaperRemote", isDirectory: true)
    }

    public static var standaloneDevicesDirectory: URL {
        standaloneStoreRoot.appendingPathComponent("devices", isDirectory: true)
    }

    /// Legacy store root from earlier DigitalPaperController builds (read-only fallback for seamless upgrades).
    private static var legacyStandaloneStoreRoot: URL {
        applicationSupportBase.appendingPathComponent("DigitalPaperController", isDirectory: true)
    }

    #if os(macOS)
    /// Legacy Sony Digital Paper App directory on macOS (used only for optional automatic one-time migration if present).
    public static var officialAppSupportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Sony Corporation/Digital Paper App/DigitalPaperApp", isDirectory: true)
    }
    #endif

    /// Saves paired credentials into DigitalPaperRemote's own independent Application Support store.
    @discardableResult
    public static func saveToStandaloneStore(
        clientId: String,
        privateKeyPEM: String,
        publicKeyPEM: String?,
        serverCertPEM: String?,
        deviceSerial: String?
    ) throws -> DPTCredentials {
        let fm = FileManager.default
        let folderName: String
        if let serial = deviceSerial?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty {
            folderName = serial.replacingOccurrences(of: "/", with: "_")
        } else {
            folderName = "default-\(clientId.prefix(8))"
        }

        let targetDir = standaloneDevicesDirectory.appendingPathComponent(folderName, isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        try clientId.trimmingCharacters(in: .whitespacesAndNewlines)
            .write(to: targetDir.appendingPathComponent("deviceid.dat"), atomically: true, encoding: .utf8)
        try privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines)
            .write(to: targetDir.appendingPathComponent("privatekey.dat"), atomically: true, encoding: .utf8)

        if let pub = publicKeyPEM, !pub.isEmpty {
            try pub.write(to: targetDir.appendingPathComponent("publickey.dat"), atomically: true, encoding: .utf8)
        }
        if let cert = serverCertPEM, !cert.isEmpty {
            try cert.write(to: targetDir.appendingPathComponent("ca.pem"), atomically: true, encoding: .utf8)
        }
        if let serial = deviceSerial?.trimmingCharacters(in: .whitespacesAndNewlines), !serial.isEmpty {
            try serial.write(to: targetDir.appendingPathComponent("workspace.dat"), atomically: true, encoding: .utf8)
            try folderName.write(to: standaloneStoreRoot.appendingPathComponent("lastdevice.dat"), atomically: true, encoding: .utf8)
        }

        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetDir.appendingPathComponent("privatekey.dat").path)

        return DPTCredentials(
            clientId: clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            privateKeyPEM: privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines),
            publicKeyPEM: publicKeyPEM,
            serverCertPEM: serverCertPEM,
            workspaceSerial: deviceSerial,
            sourcePath: targetDir.path,
            isStandaloneStore: true
        )
    }

    /// Discovers all available credentials, prioritizing DigitalPaperRemote's own standalone store first.
    public static func discoverAllCredentials(customDirectory: String? = nil) -> [DPTCredentials] {
        var results: [DPTCredentials] = []
        let fm = FileManager.default

        if let customDir = customDirectory, !customDir.isEmpty {
            let url = URL(fileURLWithPath: customDir, isDirectory: true)
            if let cred = loadFromDirectory(url, isStandalone: false) {
                results.append(cred)
            }
        }

        for (storeRoot, isCurrentStore) in [(standaloneStoreRoot, true), (legacyStandaloneStoreRoot, false)] {
            let devicesDir = storeRoot.appendingPathComponent("devices", isDirectory: true)
            let lastDevice = (try? String(contentsOf: storeRoot.appendingPathComponent("lastdevice.dat"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if let ownItems = try? fm.contentsOfDirectory(at: devicesDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                let sortedOwn = ownItems.sorted { a, b in
                    if a.lastPathComponent == lastDevice { return true }
                    if b.lastPathComponent == lastDevice { return false }
                    return a.lastPathComponent < b.lastPathComponent
                }
                for dir in sortedOwn {
                    if let cred = loadFromDirectory(dir, isStandalone: isCurrentStore) {
                        results.append(cred)
                    }
                }
            }
        }

        #if os(macOS)
        let baseDir = officialAppSupportDirectory
        let lastWorkspaceId = (try? String(contentsOf: baseDir.appendingPathComponent("lastworkspaceid.dat"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let items = try? fm.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            var ordered = items.filter { $0.lastPathComponent.hasPrefix("ws") }
            ordered.sort { a, b in
                if a.lastPathComponent == lastWorkspaceId { return true }
                if b.lastPathComponent == lastWorkspaceId { return false }
                return a.lastPathComponent < b.lastPathComponent
            }
            for dir in ordered {
                if let cred = loadFromDirectory(dir, isStandalone: false) {
                    results.append(cred)
                }
            }
        }

        let fallbackDirs = [
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/dptrp1", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/dptrp1", isDirectory: true)
        ]
        for dir in fallbackDirs {
            if let cred = loadFromDirectory(dir, isStandalone: false) {
                results.append(cred)
            }
        }
        #endif

        return results
    }

    public static func bestCredentials(matchingSerial serial: String?, customDirectory: String? = nil) -> DPTCredentials? {
        let all = discoverAllCredentials(customDirectory: customDirectory)
        guard !all.isEmpty else { return nil }

        let chosen: DPTCredentials
        if let serial, !serial.isEmpty {
            if let matched = all.first(where: { cred in
                guard let wsSerial = cred.workspaceSerial, !wsSerial.isEmpty else { return false }
                return serial == wsSerial || serial.hasSuffix(wsSerial) || wsSerial.hasSuffix(serial)
            }) {
                chosen = matched
            } else if let unbound = all.first(where: { ($0.workspaceSerial ?? "").isEmpty }) {
                chosen = unbound
            } else {
                return nil
            }
        } else {
            chosen = all[0]
        }

        if !chosen.isStandaloneStore && (customDirectory == nil || customDirectory!.isEmpty) {
            if let migrated = try? saveToStandaloneStore(
                clientId: chosen.clientId,
                privateKeyPEM: chosen.privateKeyPEM,
                publicKeyPEM: chosen.publicKeyPEM,
                serverCertPEM: chosen.serverCertPEM,
                deviceSerial: chosen.workspaceSerial ?? serial
            ) {
                return migrated
            }
        }

        return chosen
    }

    public static func loadFromDirectory(_ dir: URL, isStandalone: Bool = false) -> DPTCredentials? {
        let deviceIdURL = dir.appendingPathComponent("deviceid.dat")
        let privKeyURL = dir.appendingPathComponent("privatekey.dat")
        let pubKeyURL = dir.appendingPathComponent("publickey.dat")
        let caURL = dir.appendingPathComponent("ca.pem")
        let workspaceURL = dir.appendingPathComponent("workspace.dat")

        guard let rawId = try? String(contentsOf: deviceIdURL, encoding: .utf8),
              let rawKey = try? String(contentsOf: privKeyURL, encoding: .utf8) else {
            return nil
        }

        let clientId = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        let pem = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, pem.contains("PRIVATE KEY") else {
            return nil
        }

        let pubPEM = try? String(contentsOf: pubKeyURL, encoding: .utf8)
        let certPEM = try? String(contentsOf: caURL, encoding: .utf8)
        let wsSerial = (try? String(contentsOf: workspaceURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return DPTCredentials(
            clientId: clientId,
            privateKeyPEM: pem,
            publicKeyPEM: pubPEM,
            serverCertPEM: certPEM,
            workspaceSerial: wsSerial,
            sourcePath: dir.path,
            isStandaloneStore: isStandalone
        )
    }

    // MARK: - Backup Export & Import (.dptkey)

    public static func encodeBackupBundleData(_ cred: DPTCredentials) throws -> Data {
        let iso = ISO8601DateFormatter().string(from: Date())
        let bundle = DPTKeyBackupBundle(
            formatVersion: 1,
            exportedAt: iso,
            deviceSerial: cred.workspaceSerial,
            clientId: cred.clientId,
            privateKeyPEM: cred.privateKeyPEM,
            publicKeyPEM: cred.publicKeyPEM,
            serverCertPEM: cred.serverCertPEM
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    public static func exportBackupBundle(_ cred: DPTCredentials, to fileURL: URL) throws {
        let data = try encodeBackupBundleData(cred)
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public static func importBackup(from url: URL) throws -> DPTCredentials {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw DPTAuthError.backupImportFailed(String(localized: "File or folder does not exist"))
        }

        if isDir.boolValue {
            guard let loaded = loadFromDirectory(url, isStandalone: false) else {
                throw DPTAuthError.backupImportFailed(String(localized: "Valid deviceid.dat and privatekey.dat not found in the selected folder"))
            }
            return try saveToStandaloneStore(
                clientId: loaded.clientId,
                privateKeyPEM: loaded.privateKeyPEM,
                publicKeyPEM: loaded.publicKeyPEM,
                serverCertPEM: loaded.serverCertPEM,
                deviceSerial: loaded.workspaceSerial
            )
        } else {
            let data = try Data(contentsOf: url)
            let bundle = try JSONDecoder().decode(DPTKeyBackupBundle.self, from: data)
            guard !bundle.clientId.isEmpty, bundle.privateKeyPEM.contains("PRIVATE KEY") else {
                throw DPTAuthError.backupImportFailed(String(localized: "Invalid backup file format"))
            }
            return try saveToStandaloneStore(
                clientId: bundle.clientId,
                privateKeyPEM: bundle.privateKeyPEM,
                publicKeyPEM: bundle.publicKeyPEM,
                serverCertPEM: bundle.serverCertPEM,
                deviceSerial: bundle.deviceSerial
            )
        }
    }

    // MARK: - Cross-Platform RSA-2048 Key Generation & Signing (macOS + iOS)

    /// Generates a fresh 2048-bit RSA keypair in memory and exports OpenSSL-compatible PEM strings
    /// using cross-platform `SecKeyCopyExternalRepresentation` (identical on macOS and iOS).
    public static func generateRSA2048KeyPair() throws -> (privateKeyPEM: String, publicKeyPEM: String) {
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: false
            ]
        ]

        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Unknown error"
            throw DPTAuthError.keyGenerationFailed(msg)
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw DPTAuthError.keyGenerationFailed("Unable to extract RSA public key")
        }

        guard let privPKCS1 = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Failed to export private key"
            throw DPTAuthError.keyGenerationFailed(msg)
        }
        guard let pubPKCS1 = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Failed to export public key"
            throw DPTAuthError.keyGenerationFailed(msg)
        }

        let privPEM = pemArmor(privPKCS1, header: "-----BEGIN RSA PRIVATE KEY-----", footer: "-----END RSA PRIVATE KEY-----")
        let spkiPubDER = wrapRSAPublicKeySPKI(pubPKCS1)
        let pubPEM = pemArmor(spkiPubDER, header: "-----BEGIN RSA PUBLIC KEY-----", footer: "-----END RSA PUBLIC KEY-----")
        return (privPEM, pubPEM)
    }

    /// Signs the server's challenge nonce with RSA-SHA256 and returns Base64.
    public static func signNonce(_ nonce: String, privateKeyPEM: String) throws -> String {
        let secKey = try loadRSAPrivateKey(fromPEM: privateKeyPEM)
        guard let messageData = nonce.data(using: .isoLatin1) else {
            throw DPTAuthError.signingFailed("Failed to encode challenge nonce")
        }

        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            secKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            messageData as CFData,
            &error
        ) as Data? else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Unknown error"
            throw DPTAuthError.signingFailed(msg)
        }

        return signature.base64EncodedString()
    }

    private static func pemArmor(_ der: Data, header: String, footer: String) -> String {
        let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "\(header)\n\(b64)\n\(footer)\n"
    }

    private static func asn1Length(_ len: Int) -> [UInt8] {
        if len < 128 { return [UInt8(len)] }
        var bytes: [UInt8] = []
        var v = len
        while v > 0 {
            bytes.insert(UInt8(v & 0xff), at: 0)
            v >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func wrapRSAPublicKeySPKI(_ pkcs1Pub: Data) -> Data {
        let algId: [UInt8] = [0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00]
        let bitStringPayload = [UInt8(0x00)] + [UInt8](pkcs1Pub)
        let bitString = [UInt8(0x03)] + asn1Length(bitStringPayload.count) + bitStringPayload
        let seqPayload = algId + bitString
        return Data([UInt8(0x30)] + asn1Length(seqPayload.count) + seqPayload)
    }

    private static func loadRSAPrivateKey(fromPEM pem: String) throws -> SecKey {
        let lines = pem.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.hasPrefix("-----") && !$0.isEmpty }
        let b64 = lines.joined()

        if let derData = Data(base64Encoded: b64) {
            let strippedDER = stripPKCS8HeaderIfNeeded(derData)
            let attrs: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
                kSecAttrKeySizeInBits: 2048
            ]
            var err: Unmanaged<CFError>?
            if let key = SecKeyCreateWithData(strippedDER as CFData, attrs as CFDictionary, &err) {
                return key
            }
        }

        throw DPTAuthError.invalidPrivateKey("Unsupported private key format")
    }

    private static func stripPKCS8HeaderIfNeeded(_ der: Data) -> Data {
        let rsaOID: [UInt8] = [0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00]
        let bytes = [UInt8](der)
        guard bytes.count > 32,
              let oidRange = bytes.firstRange(of: rsaOID) else {
            return der
        }
        var idx = oidRange.upperBound
        guard idx < bytes.count, bytes[idx] == 0x04 else { return der }
        idx += 1
        guard idx < bytes.count else { return der }
        let lenByte = bytes[idx]
        idx += 1
        if lenByte & 0x80 != 0 {
            let countBytes = Int(lenByte & 0x7f)
            idx += countBytes
        }
        guard idx < bytes.count else { return der }
        return Data(bytes[idx...])
    }
}
