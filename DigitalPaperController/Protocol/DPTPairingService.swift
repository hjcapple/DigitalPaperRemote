import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum DPTPairingError: LocalizedError {
    case connectionFailed(String)
    case protocolMismatch(String)
    case wrongPIN
    case cryptoFailed(String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let msg):
            return String(localized: "Unable to connect to Digital Paper pairing port: \(msg)")
        case .protocolMismatch(let msg):
            return String(localized: "Pairing handshake error: \(msg)")
        case .wrongPIN:
            return String(localized: "Incorrect PIN. Please check the digits shown on your Digital Paper screen and try again.")
        case .cryptoFailed(let msg):
            return String(localized: "Pairing cryptographic verification failed: \(msg)")
        }
    }
}

public final class DPTPendingPairingSession: @unchecked Sendable {
    public let endpoint: DPTConnectionEndpoint
    public let deviceInfo: DPTRegisterInfo
    fileprivate let forwarder: LocalPortForwarder
    fileprivate let n1: Data
    fileprivate let n2: Data
    fileprivate let mac: Data
    fileprivate let ya: Data
    fileprivate let yb: Data
    fileprivate let m2hmac: Data
    fileprivate let eHash: Data
    fileprivate let m3hmac: Data
    fileprivate let authKey: Data
    fileprivate let keyWrapKey: Data

    fileprivate init(
        endpoint: DPTConnectionEndpoint,
        deviceInfo: DPTRegisterInfo,
        forwarder: LocalPortForwarder,
        n1: Data,
        n2: Data,
        mac: Data,
        ya: Data,
        yb: Data,
        m2hmac: Data,
        eHash: Data,
        m3hmac: Data,
        authKey: Data,
        keyWrapKey: Data
    ) {
        self.endpoint = endpoint
        self.deviceInfo = deviceInfo
        self.forwarder = forwarder
        self.n1 = n1
        self.n2 = n2
        self.mac = mac
        self.ya = ya
        self.yb = yb
        self.m2hmac = m2hmac
        self.eHash = eHash
        self.m3hmac = m3hmac
        self.authKey = authKey
        self.keyWrapKey = keyWrapKey
    }

    deinit {
        forwarder.stop()
    }
}

/// Complete standalone implementation of Sony Digital Paper's Diffie-Hellman + PIN registration protocol (`mw-reg-ctrl/lib/registrar.js`).
/// Requires zero official app installation and zero touch input on the Digital Paper screen!
public enum DPTPairingService {
    // RFC 3526 2048-bit MODP Group 14 prime (`DHP2014` in `authadpt.js`)
    private static let dhp2014Hex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" +
        "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
        "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
        "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
        "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D" +
        "C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F" +
        "83655D23DCA3AD961C62F356208552BB9ED529077096966D" +
        "670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B" +
        "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9" +
        "DE2BCBF6955817183995497CEA956AE515D2261898FA0510" +
        "15728E5A8AACAA68FFFFFFFFFFFFFFFF"

    /// Phase 1: Connects to `:8080`, negotiates DH-2048 ephemeral keys, and triggers the PIN display on the E-Ink screen.
    public static func beginPairing(endpoint: DPTConnectionEndpoint) async throws -> DPTPendingPairingSession {
        let fw = LocalPortForwarder(
            remoteHost: endpoint.host,
            remotePort: DPTClient.deviceHTTPPort,
            bsdInterface: endpoint.bsdInterface
        )
        let localPort = try fw.start()

        do {
            // Query device serial & model info over HTTP :8080
            let regInfo = (try? await fetchRegisterInfo(localPort: localPort, fallbackEndpoint: endpoint))
                ?? DPTRegisterInfo(deviceColor: nil, modelName: endpoint.productName, serialNumber: endpoint.usbSerialNumber, skuCode: nil)

            // Clear any previous stale PIN screen
            _ = try? await httpJSONRequest(localPort: localPort, method: "PUT", path: "/register/cleanup", bodyObj: nil)

            // Step M1: POST /register/pin
            let (m1Data, m1Resp) = try await httpJSONRequest(localPort: localPort, method: "POST", path: "/register/pin", bodyObj: nil)
            guard m1Resp.statusCode == 200 else {
                throw DPTPairingError.connectionFailed("POST /register/pin returned HTTP \(m1Resp.statusCode)")
            }
            guard let m1 = try JSONSerialization.jsonObject(with: m1Data) as? [String: Any],
                  let aStr = m1["a"] as? String,
                  let bStr = m1["b"] as? String,
                  let cStr = m1["c"] as? String,
                  let n1 = Data(base64Encoded: aStr),
                  let mac = Data(base64Encoded: bStr),
                  let yb = Data(base64Encoded: cStr) else {
                throw DPTPairingError.protocolMismatch("Failed to parse M1 response parameters")
            }

            let n2 = randomBytes(count: 16)

            // Compute DH keys off the main thread
            let (ya, authKey, keyWrapKey) = try await Task.detached(priority: .userInitiated) {
                try generateDHAndDerivedKeys(ybRaw: yb, n1: n1, mac: mac, n2: n2)
            }.value

            // Step M2: POST /register/hash -> causes PIN code to appear on E-Ink screen
            let m2Input = n1 + mac + yb + n1 + n2 + mac + ya
            let m2hmac = hmacSHA256(data: m2Input, key: authKey)
            let m2Body: [String: String] = [
                "a": n1.base64EncodedString(),
                "b": n2.base64EncodedString(),
                "c": mac.base64EncodedString(),
                "d": ya.base64EncodedString(),
                "e": m2hmac.base64EncodedString()
            ]

            let (m3Data, m3Resp) = try await httpJSONRequest(localPort: localPort, method: "POST", path: "/register/hash", bodyObj: m2Body)
            guard m3Resp.statusCode == 200 else {
                let errText = String(data: m3Data, encoding: .utf8) ?? ""
                throw DPTPairingError.protocolMismatch("POST /register/hash failed (HTTP \(m3Resp.statusCode)) \(errText)")
            }

            guard let m3 = try JSONSerialization.jsonObject(with: m3Data) as? [String: Any],
                  let m3a = m3["a"] as? String,
                  let m3b = m3["b"] as? String,
                  let m3e = m3["e"] as? String,
                  let m3N2 = Data(base64Encoded: m3a),
                  let eHash = Data(base64Encoded: m3b),
                  let m3hmac = Data(base64Encoded: m3e) else {
                throw DPTPairingError.protocolMismatch("Failed to parse M3 response parameters")
            }

            guard m3N2 == n2 else {
                throw DPTPairingError.cryptoFailed("M3 nonce N2 mismatch")
            }
            let expectedM3Hmac = hmacSHA256(data: n1 + n2 + mac + ya + m2hmac + n2 + eHash, key: authKey)
            guard m3hmac == expectedM3Hmac else {
                throw DPTPairingError.cryptoFailed("M3 HMAC verification failed")
            }

            return DPTPendingPairingSession(
                endpoint: endpoint,
                deviceInfo: regInfo,
                forwarder: fw,
                n1: n1,
                n2: n2,
                mac: mac,
                ya: ya,
                yb: yb,
                m2hmac: m2hmac,
                eHash: eHash,
                m3hmac: m3hmac,
                authKey: authKey,
                keyWrapKey: keyWrapKey
            )
        } catch {
            fw.stop()
            throw error
        }
    }

    /// Phase 2: Verifies the PIN displayed on the E-Ink screen, generates a fresh RSA-2048 keypair + UUID,
    /// registers the public key on the Digital Paper, dismisses the PIN screen, and saves credentials locally.
    public static func completePairing(session: DPTPendingPairingSession, pin: String) async throws -> DPTCredentials {
        let trimmedPIN = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPIN.isEmpty, let pinData = trimmedPIN.data(using: .utf8) else {
            throw DPTPairingError.wrongPIN
        }

        let localPort = session.forwarder.localPort
        let psk = hmacSHA256(data: pinData, key: session.authKey)
        let rs = randomBytes(count: 16)
        let rHash = hmacSHA256(data: rs + psk + session.yb + session.ya, key: session.authKey)
        let wrappedRs = try wrapData(rs, authKey: session.authKey, keyWrapKey: session.keyWrapKey)
        let m4hmac = hmacSHA256(
            data: session.n2 + session.eHash + session.m3hmac + session.n1 + rHash + wrappedRs,
            key: session.authKey
        )

        let m4Body: [String: String] = [
            "a": session.n1.base64EncodedString(),
            "b": rHash.base64EncodedString(),
            "d": wrappedRs.base64EncodedString(),
            "e": m4hmac.base64EncodedString()
        ]

        // Step M4 -> M5: POST /register/ca
        let (m5Data, m5Resp) = try await httpJSONRequest(localPort: localPort, method: "POST", path: "/register/ca", bodyObj: m4Body)
        if m5Resp.statusCode == 403 {
            throw DPTPairingError.wrongPIN
        }
        guard m5Resp.statusCode == 200 else {
            throw DPTPairingError.protocolMismatch("POST /register/ca returned HTTP \(m5Resp.statusCode)")
        }

        guard let m5 = try JSONSerialization.jsonObject(with: m5Data) as? [String: Any],
              let m5a = m5["a"] as? String,
              let m5d = m5["d"] as? String,
              let m5e = m5["e"] as? String,
              let m5N2 = Data(base64Encoded: m5a),
              let wrappedEsCert = Data(base64Encoded: m5d),
              let m5hmac = Data(base64Encoded: m5e) else {
            throw DPTPairingError.protocolMismatch("Failed to parse M5 certificate response")
        }

        guard m5N2 == session.n2 else {
            throw DPTPairingError.cryptoFailed("M5 nonce N2 mismatch")
        }

        let expectedM5Hmac = hmacSHA256(
            data: session.n1 + rHash + wrappedRs + m4hmac + session.n2 + wrappedEsCert,
            key: session.authKey
        )
        guard m5hmac == expectedM5Hmac else {
            throw DPTPairingError.wrongPIN
        }

        let esCert = try unwrapData(wrappedEsCert, authKey: session.authKey, keyWrapKey: session.keyWrapKey)
        guard esCert.count > 16 else {
            throw DPTPairingError.cryptoFailed("Invalid M5 unwrapped payload length")
        }
        let es = esCert.prefix(16)
        let certData = esCert.dropFirst(16)
        let certPEM = String(data: certData, encoding: .utf8)

        let expectedEHash = hmacSHA256(data: Data(es) + psk + session.yb + session.ya, key: session.authKey)
        guard expectedEHash == session.eHash else {
            throw DPTPairingError.wrongPIN
        }

        // Generate fresh RSA-2048 keypair and client UUID
        let (privPEM, pubPEM) = try await Task.detached(priority: .userInitiated) {
            try DPTAuthStore.generateRSA2048KeyPair()
        }.value
        let newClientId = UUID().uuidString.lowercased()

        guard let idBytes = newClientId.data(using: .utf8),
              let pubBytes = pubPEM.data(using: .utf8) else {
            throw DPTPairingError.cryptoFailed("Failed to encode public key")
        }

        let wrappedDIDKPUBC = try wrapData(idBytes + pubBytes, authKey: session.authKey, keyWrapKey: session.keyWrapKey)
        let m6hmac = hmacSHA256(
            data: session.n2 + wrappedEsCert + m5hmac + session.n1 + wrappedDIDKPUBC,
            key: session.authKey
        )

        let m6Body: [String: String] = [
            "a": session.n1.base64EncodedString(),
            "d": wrappedDIDKPUBC.base64EncodedString(),
            "e": m6hmac.base64EncodedString()
        ]

        // Step M6: POST /register
        let (_, m6Resp) = try await httpJSONRequest(localPort: localPort, method: "POST", path: "/register", bodyObj: m6Body)
        guard m6Resp.statusCode == 204 || m6Resp.statusCode == 200 else {
            throw DPTPairingError.protocolMismatch("POST /register failed (HTTP \(m6Resp.statusCode))")
        }

        // Dismiss the PIN / thumbprint dialog on the Digital Paper E-Ink screen
        _ = try? await httpJSONRequest(localPort: localPort, method: "PUT", path: "/register/cleanup", bodyObj: nil)
        session.forwarder.stop()

        let serial = session.deviceInfo.serialNumber ?? session.endpoint.usbSerialNumber
        return try DPTAuthStore.saveToStandaloneStore(
            clientId: newClientId,
            privateKeyPEM: privPEM,
            publicKeyPEM: pubPEM,
            serverCertPEM: certPEM,
            deviceSerial: serial
        )
    }

    public static func cancelPairing(session: DPTPendingPairingSession) async {
        let port = session.forwarder.localPort
        if port > 0 {
            _ = try? await httpJSONRequest(localPort: port, method: "PUT", path: "/register/cleanup", bodyObj: nil)
        }
        session.forwarder.stop()
    }

    // MARK: - HTTP :8080 Helper

    private static func fetchRegisterInfo(localPort: UInt16, fallbackEndpoint: DPTConnectionEndpoint) async throws -> DPTRegisterInfo {
        let (infoData, infoResp) = try await httpJSONRequest(localPort: localPort, method: "GET", path: "/register/information", bodyObj: nil)
        if infoResp.statusCode == 200,
           let parsed = try? JSONDecoder().decode(DPTRegisterInfo.self, from: infoData) {
            return parsed
        }
        let (snData, snResp) = try await httpJSONRequest(localPort: localPort, method: "GET", path: "/register/serial_number", bodyObj: nil)
        if snResp.statusCode == 200,
           let val = try? JSONDecoder().decode(DPTCommonValue.self, from: snData) {
            return DPTRegisterInfo(deviceColor: nil, modelName: fallbackEndpoint.productName, serialNumber: val.value, skuCode: nil)
        }
        return DPTRegisterInfo(deviceColor: nil, modelName: fallbackEndpoint.productName, serialNumber: fallbackEndpoint.usbSerialNumber, skuCode: nil)
    }

    private static func httpJSONRequest(
        localPort: UInt16,
        method: String,
        path: String,
        bodyObj: [String: String]?
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: "http://127.0.0.1:\(localPort)\(path)") else {
            throw DPTPairingError.connectionFailed("Invalid URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = method
        req.setValue("digitalpaper.local:8080", forHTTPHeaderField: "Host")
        if let bodyObj {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.allowsCellularAccess = false
        cfg.httpShouldSetCookies = false
        let ephemeralSession = URLSession(configuration: cfg)
        defer { ephemeralSession.finishTasksAndInvalidate() }
        let (data, resp) = try await ephemeralSession.data(for: req)
        guard let httpResp = resp as? HTTPURLResponse else {
            throw DPTPairingError.connectionFailed("No HTTP response received")
        }
        return (data, httpResp)
    }

    // MARK: - Cryptographic Primitives (`authadpt.js` compatible)

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    private static func hmacSHA256(data: Data, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    private static func generateDHAndDerivedKeys(
        ybRaw: Data,
        n1: Data,
        mac: Data,
        n2: Data
    ) throws -> (ya: Data, authKey: Data, keyWrapKey: Data) {
        let p = DPTBigUInt(bigEndianBytes: hexToBytes(dhp2014Hex))
        let g = DPTBigUInt(2)
        let ybInt = DPTBigUInt(bigEndianBytes: [UInt8](ybRaw))

        // Generate 256-bit private exponent `xa`; ensure both `ya` and `zz` are full 256-byte big-endian with non-zero MSB
        // so Node `Buffer` / Java `BigInteger` / Python `to_bytes(256)` representations agree 100%.
        var yaRawBytes: [UInt8] = []
        var zzRawBytes: [UInt8] = []
        for _ in 0..<16 {
            var xaBytes = [UInt8](randomBytes(count: 32))
            xaBytes[0] |= 0x80
            let xa = DPTBigUInt(bigEndianBytes: xaBytes)
            let yaVal = DPTBigUInt.modPow(base: g, exp: xa, mod: p)
            let zzVal = DPTBigUInt.modPow(base: ybInt, exp: xa, mod: p)
            let yaB = yaVal.toBigEndianBytes(paddedTo: 256)
            let zzB = zzVal.toBigEndianBytes(paddedTo: 256)
            if yaB.count == 256, yaB[0] != 0, zzB.count == 256, zzB[0] != 0 {
                yaRawBytes = yaB
                zzRawBytes = zzB
                break
            }
        }
        guard yaRawBytes.count == 256, zzRawBytes.count == 256 else {
            throw DPTPairingError.cryptoFailed("DH key generation failed")
        }

        let yaData = Data([0x00] + yaRawBytes)
        let zzData = Data(zzRawBytes)
        let salt = n1 + mac + n2

        var derived = [UInt8](repeating: 0, count: 48)
        let status = zzData.withUnsafeBytes { zzPtr -> Int32 in
            salt.withUnsafeBytes { saltPtr -> Int32 in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    zzPtr.baseAddress?.assumingMemoryBound(to: Int8.self), zzData.count,
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    10000,
                    &derived, 48
                )
            }
        }
        guard status == kCCSuccess else {
            throw DPTPairingError.cryptoFailed("PBKDF2 key derivation failed (\(status))")
        }

        return (yaData, Data(derived[0..<32]), Data(derived[32..<48]))
    }

    private static func wrapData(_ plain: Data, authKey: Data, keyWrapKey: Data) throws -> Data {
        let kwa = hmacSHA256(data: plain, key: authKey).prefix(8)
        let payload = plain + kwa
        let iv = randomBytes(count: 16)

        var outBuf = [UInt8](repeating: 0, count: payload.count + kCCBlockSizeAES128)
        var outLen: Int = 0

        let status = keyWrapKey.withUnsafeBytes { keyPtr -> CCCryptorStatus in
            iv.withUnsafeBytes { ivPtr -> CCCryptorStatus in
                payload.withUnsafeBytes { inPtr -> CCCryptorStatus in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress, keyWrapKey.count,
                        ivPtr.baseAddress,
                        inPtr.baseAddress, payload.count,
                        &outBuf, outBuf.count,
                        &outLen
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw DPTPairingError.cryptoFailed("AES-128-CBC encryption failed (\(status))")
        }

        return Data(outBuf[0..<outLen]) + iv
    }

    private static func unwrapData(_ wrapped: Data, authKey: Data, keyWrapKey: Data) throws -> Data {
        guard wrapped.count > 24 else {
            throw DPTPairingError.cryptoFailed("Ciphertext too short")
        }
        let cipherData = Data(wrapped.prefix(wrapped.count - 16))
        let iv = Data(wrapped.suffix(16))

        var outBuf = [UInt8](repeating: 0, count: cipherData.count + kCCBlockSizeAES128)
        var outLen: Int = 0

        let status = keyWrapKey.withUnsafeBytes { keyPtr -> CCCryptorStatus in
            iv.withUnsafeBytes { ivPtr -> CCCryptorStatus in
                cipherData.withUnsafeBytes { inPtr -> CCCryptorStatus in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress, keyWrapKey.count,
                        ivPtr.baseAddress,
                        inPtr.baseAddress, cipherData.count,
                        &outBuf, outBuf.count,
                        &outLen
                    )
                }
            }
        }
        guard status == kCCSuccess, outLen >= 8 else {
            throw DPTPairingError.cryptoFailed("AES-128-CBC decryption failed")
        }

        let decrypted = Data(outBuf[0..<outLen])
        let unwrapped = Data(decrypted.prefix(decrypted.count - 8))
        let kwa = Data(decrypted.suffix(8))
        let expectedKwa = Data(hmacSHA256(data: unwrapped, key: authKey).prefix(8))

        guard kwa == expectedKwa else {
            throw DPTPairingError.cryptoFailed("KWA integrity check mismatch")
        }
        return unwrapped
    }

    private static func hexToBytes(_ hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            if let b = UInt8(hex[idx..<next], radix: 16) {
                bytes.append(b)
            }
            idx = next
        }
        return bytes
    }
}

// MARK: - Compact Arbitrary-Precision Unsigned Integer for 2048-bit DH

private struct DPTBigUInt: Sendable {
    var limbs: [UInt32] // little-endian 32-bit limbs

    init(_ value: UInt32 = 0) {
        self.limbs = value == 0 ? [] : [value]
    }

    init(bigEndianBytes bytes: [UInt8]) {
        var slice = bytes[...]
        while slice.first == 0 {
            slice = slice.dropFirst()
        }
        var res: [UInt32] = []
        res.reserveCapacity((slice.count + 3) / 4)
        var end = slice.endIndex
        while end > slice.startIndex {
            let start = slice.index(end, offsetBy: -4, limitedBy: slice.startIndex) ?? slice.startIndex
            var word: UInt32 = 0
            for b in slice[start..<end] {
                word = (word << 8) | UInt32(b)
            }
            res.append(word)
            end = start
        }
        self.limbs = res
        normalize()
    }

    mutating func normalize() {
        while limbs.last == 0 {
            limbs.removeLast()
        }
    }

    var isZero: Bool { limbs.isEmpty }

    var bitLength: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    func testBit(_ bit: Int) -> Bool {
        let idx = bit >> 5
        guard idx < limbs.count else { return false }
        return ((limbs[idx] >> (bit & 31)) & 1) == 1
    }

    func toBigEndianBytes(paddedTo length: Int = 0) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(limbs.count * 4)
        for word in limbs.reversed() {
            out.append(UInt8((word >> 24) & 0xff))
            out.append(UInt8((word >> 16) & 0xff))
            out.append(UInt8((word >> 8) & 0xff))
            out.append(UInt8(word & 0xff))
        }
        while out.first == 0 {
            out.removeFirst()
        }
        if out.count < length {
            return [UInt8](repeating: 0, count: length - out.count) + out
        }
        return out
    }

    static func compare(_ a: DPTBigUInt, _ b: DPTBigUInt) -> Int {
        if a.limbs.count != b.limbs.count {
            return a.limbs.count < b.limbs.count ? -1 : 1
        }
        for i in stride(from: a.limbs.count - 1, through: 0, by: -1) {
            if a.limbs[i] != b.limbs[i] {
                return a.limbs[i] < b.limbs[i] ? -1 : 1
            }
        }
        return 0
    }

    static func sub(_ a: DPTBigUInt, _ b: DPTBigUInt) -> DPTBigUInt {
        var res = [UInt32](repeating: 0, count: a.limbs.count)
        var borrow: UInt64 = 0
        for i in 0..<a.limbs.count {
            let av = UInt64(a.limbs[i])
            let bv = i < b.limbs.count ? UInt64(b.limbs[i]) : 0
            let diff = av &- bv &- borrow
            res[i] = UInt32(truncatingIfNeeded: diff)
            borrow = (av < bv + borrow) ? 1 : 0
        }
        var out = DPTBigUInt()
        out.limbs = res
        out.normalize()
        return out
    }

    static func mul(_ a: DPTBigUInt, _ b: DPTBigUInt) -> DPTBigUInt {
        if a.isZero || b.isZero { return DPTBigUInt(0) }
        var res = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let av = UInt64(a.limbs[i])
            for j in 0..<b.limbs.count {
                let prod = av * UInt64(b.limbs[j]) + UInt64(res[i + j]) + carry
                res[i + j] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
            res[i + b.limbs.count] = UInt32(truncatingIfNeeded: UInt64(res[i + b.limbs.count]) + carry)
        }
        var out = DPTBigUInt()
        out.limbs = res
        out.normalize()
        return out
    }

    mutating func shiftLeftOneAddBit(_ bit: UInt32) {
        var carry = bit
        for i in 0..<limbs.count {
            let nextCarry = limbs[i] >> 31
            limbs[i] = (limbs[i] << 1) | carry
            carry = nextCarry
        }
        if carry != 0 {
            limbs.append(carry)
        }
    }

    static func mod(_ a: DPTBigUInt, _ m: DPTBigUInt) -> DPTBigUInt {
        if compare(a, m) < 0 { return a }
        var rem = DPTBigUInt(0)
        rem.limbs.reserveCapacity(m.limbs.count + 1)
        for bit in stride(from: a.bitLength - 1, through: 0, by: -1) {
            rem.shiftLeftOneAddBit(a.testBit(bit) ? 1 : 0)
            if compare(rem, m) >= 0 {
                rem = sub(rem, m)
            }
        }
        return rem
    }

    static func modPow(base: DPTBigUInt, exp: DPTBigUInt, mod m: DPTBigUInt) -> DPTBigUInt {
        var result = DPTBigUInt(1)
        var b = mod(base, m)
        let totalBits = exp.bitLength
        for bit in 0..<totalBits {
            if exp.testBit(bit) {
                result = mod(mul(result, b), m)
            }
            if bit + 1 < totalBits {
                b = mod(mul(b, b), m)
            }
        }
        return result
    }
}
