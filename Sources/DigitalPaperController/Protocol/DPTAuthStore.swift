import Foundation
import Security

public struct DPTCredentials: Sendable, Equatable {
    public let clientId: String
    public let privateKeyPEM: String
    public let workspaceSerial: String?
    public let sourcePath: String

    public init(clientId: String, privateKeyPEM: String, workspaceSerial: String?, sourcePath: String) {
        self.clientId = clientId
        self.privateKeyPEM = privateKeyPEM
        self.workspaceSerial = workspaceSerial
        self.sourcePath = sourcePath
    }
}

public enum DPTAuthError: LocalizedError {
    case credentialsNotFound
    case invalidPrivateKey(String)
    case signingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .credentialsNotFound:
            return "未找到官方 Digital Paper App 的配对密钥（deviceid.dat / privatekey.dat）。请确认曾在此 Mac 上配对过设备，或在设置中手动选择密钥目录。"
        case .invalidPrivateKey(let detail):
            return "无法解析 RSA 私钥: \(detail)"
        case .signingFailed(let detail):
            return "RSA-SHA256 签名失败: \(detail)"
        }
    }
}

public enum DPTAuthStore {
    public static var officialAppSupportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Sony Corporation/Digital Paper App/DigitalPaperApp", isDirectory: true)
    }

    /// Discovers all paired credential sets saved by Sony's official Digital Paper App (or dpt-rp1-py).
    public static func discoverAllCredentials(customDirectory: String? = nil) -> [DPTCredentials] {
        var results: [DPTCredentials] = []
        let fm = FileManager.default

        if let customDir = customDirectory, !customDir.isEmpty {
            let url = URL(fileURLWithPath: customDir, isDirectory: true)
            if let cred = loadFromDirectory(url) {
                results.append(cred)
            }
        }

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
                if let cred = loadFromDirectory(dir) {
                    results.append(cred)
                }
            }
        }

        // Also check common dpt-rp1-py locations as fallback
        let fallbackDirs = [
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/dptrp1", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/dptrp1", isDirectory: true)
        ]
        for dir in fallbackDirs {
            if let cred = loadFromDirectory(dir) {
                results.append(cred)
            }
        }

        return results
    }

    public static func bestCredentials(matchingSerial serial: String?, customDirectory: String? = nil) -> DPTCredentials? {
        let all = discoverAllCredentials(customDirectory: customDirectory)
        guard !all.isEmpty else { return nil }

        if let serial, !serial.isEmpty {
            if let exactOrSuffix = all.first(where: { cred in
                guard let wsSerial = cred.workspaceSerial, !wsSerial.isEmpty else { return false }
                return serial == wsSerial || serial.hasSuffix(wsSerial) || wsSerial.hasSuffix(serial)
            }) {
                return exactOrSuffix
            }
        }
        return all.first
    }

    public static func loadFromDirectory(_ dir: URL) -> DPTCredentials? {
        let deviceIdURL = dir.appendingPathComponent("deviceid.dat")
        let privKeyURL = dir.appendingPathComponent("privatekey.dat")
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

        let wsSerial = (try? String(contentsOf: workspaceURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return DPTCredentials(
            clientId: clientId,
            privateKeyPEM: pem,
            workspaceSerial: wsSerial,
            sourcePath: dir.path
        )
    }

    /// Signs the server's challenge nonce with RSA-SHA256 (matching Node `crypto.createSign('RSA-SHA256')` on binary bytes) and returns Base64.
    public static func signNonce(_ nonce: String, privateKeyPEM: String) throws -> String {
        let secKey = try loadRSAPrivateKey(fromPEM: privateKeyPEM)
        guard let messageData = nonce.data(using: .isoLatin1) else {
            throw DPTAuthError.signingFailed("Nonce 编码失败")
        }

        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            secKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            messageData as CFData,
            &error
        ) as Data? else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "未知错误"
            throw DPTAuthError.signingFailed(msg)
        }

        return signature.base64EncodedString()
    }

    private static func loadRSAPrivateKey(fromPEM pem: String) throws -> SecKey {
        // First try direct DER extraction (works for PKCS#1 `BEGIN RSA PRIVATE KEY` without touching Keychain)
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

        // Fallback to SecItemImport without keychain
        var format = SecExternalFormat.formatOpenSSL
        var itemType = SecExternalItemType.itemTypePrivateKey
        var outItems: CFArray?
        if let pemData = pem.data(using: .utf8) {
            let status = SecItemImport(pemData as CFData, nil, &format, &itemType, [], nil, nil, &outItems)
            if status == errSecSuccess,
               let array = outItems as? [Any],
               let first = array.first {
                // Safe toll-free check
                if CFGetTypeID(first as CFTypeRef) == SecKeyGetTypeID() {
                    return (first as! SecKey)
                }
            }
        }

        throw DPTAuthError.invalidPrivateKey("不支持的私钥格式")
    }

    /// If PKCS#8 RSA private key (`BEGIN PRIVATE KEY`), strips the PKCS#8 wrapper down to PKCS#1 RSAPrivateKey DER.
    private static func stripPKCS8HeaderIfNeeded(_ der: Data) -> Data {
        // PKCS#8 RSA OID header: 30 82 xx xx 02 01 00 30 0d 06 09 2a 86 48 86 f7 0d 01 01 01 05 00 04 82 xx xx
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
