import Foundation
import CommonCrypto
import Security

/// 洛雪脚本用到的 `lx.utils` 底层实现。全部是纯函数，不碰 JS 上下文。
public enum LXScriptCrypto {
    // MARK: - 编码

    public static func md5Hex(_ text: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        let bytes = Array(text.utf8)
        bytes.withUnsafeBytes { buffer in
            _ = CC_MD5(buffer.baseAddress, CC_LONG(bytes.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// `buffer.from` 只支持脚本常用的三种格式：utf8 / base64 / hex。
    public static func bytes(from text: String, format: String) -> [UInt8]? {
        switch format.lowercased() {
        case "utf8", "utf-8":
            return Array(text.utf8)
        case "base64":
            guard let data = Data(base64Encoded: normalizeBase64(text)) else { return nil }
            return [UInt8](data)
        case "hex":
            return bytes(fromHex: text)
        default:
            return nil
        }
    }

    /// `buffer.bufToString` 的对应实现。
    public static func string(from bytes: [UInt8], format: String) -> String? {
        switch format.lowercased() {
        case "utf8", "utf-8":
            return String(bytes: bytes, encoding: .utf8)
        case "base64":
            return Data(bytes).base64EncodedString()
        case "hex":
            return bytes.map { String(format: "%02x", $0) }.joined()
        default:
            return nil
        }
    }

    public static func bytes(fromHex text: String) -> [UInt8]? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }

    static func normalizeBase64(_ text: String) -> String {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder > 0 { value += String(repeating: "=", count: 4 - remainder) }
        return value
    }

    // MARK: - 随机

    public static func randomBytes(_ count: Int) -> [UInt8] {
        let size = max(0, min(count, 1 << 20))
        var generator = SystemRandomNumberGenerator()
        return (0..<size).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    // MARK: - AES

    /// 只支持脚本里出现的两种模式：`aes-128-cbc` 与 `aes-128-ecb`（PKCS7 填充）。
    public static func aesEncrypt(bytes: [UInt8], mode: String, key: [UInt8], iv: [UInt8]?) -> [UInt8]? {
        let normalizedMode = mode.lowercased()
        guard normalizedMode == "aes-128-cbc" || normalizedMode == "aes-128-ecb" else { return nil }
        let keyLength = key.count
        guard keyLength == 16 || keyLength == 24 || keyLength == 32 else { return nil }
        var options = CCOptions(kCCOptionPKCS7Padding)
        var effectiveIV = [UInt8](repeating: 0, count: 16)
        if normalizedMode == "aes-128-cbc" {
            guard let iv, iv.count == 16 else { return nil }
            effectiveIV = iv
        } else {
            options |= CCOptions(kCCOptionECBMode)
        }
        var output = [UInt8](repeating: 0, count: bytes.count + 16)
        var moved = 0
        let status = bytes.withUnsafeBytes { inputBuffer in
            key.withUnsafeBytes { keyBuffer in
                effectiveIV.withUnsafeBytes { ivBuffer in
                    CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBuffer.baseAddress,
                        keyLength,
                        ivBuffer.baseAddress,
                        inputBuffer.baseAddress,
                        bytes.count,
                        &output,
                        output.count,
                        &moved
                    )
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), moved > 0 else { return nil }
        return Array(output.prefix(moved))
    }

    // MARK: - RSA

    /// `crypto.rsaEncrypt`：公钥可能给 base64 DER（PKCS#1 或 X.509），也可能是 PEM。
    /// 统一剥掉 PEM 头尾，再按 iOS 能接受的形式构造 SecKey（PKCS#1 v1.5 填充）。
    public static func rsaEncrypt(bytes: [UInt8], publicKey: String) -> [UInt8]? {
        let stripped = publicKey
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard var der = Data(base64Encoded: normalizeBase64(stripped)) else { return nil }
        // Security 只吃 PKCS#1；X.509 的 SPKI 头部长度随模数变化，找 BIT STRING 起点再切。
        if let key = SecKeyCreateWithData(der as CFData, rsaAttributes, nil) {
            return encryptWith(key: key, bytes: bytes)
        }
        guard let range = bitStringRange(in: der) else { return nil }
        der = der.subdata(in: range)
        guard let key = SecKeyCreateWithData(der as CFData, rsaAttributes, nil) else { return nil }
        return encryptWith(key: key, bytes: bytes)
    }

    static let rsaAttributes: CFDictionary = [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        kSecAttrKeyClass as String: kSecAttrKeyClassPublic
    ] as CFDictionary

    static func encryptWith(key: SecKey, bytes: [UInt8]) -> [UInt8]? {
        guard bytes.isEmpty == false else { return nil }
        var error: Unmanaged<CFError>?
        let data = Data(bytes) as CFData
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data, &error) else {
            _ = error?.takeRetainedValue()
            return nil
        }
        return [UInt8](encrypted as Data)
    }

    /// 在 DER 里定位 SPKI 的 BIT STRING 内容（`03 82 xx xx 00 …`）。
    static func bitStringRange(in der: Data) -> Range<Int>? {
        let bytes = [UInt8](der)
        guard bytes.count > 4 else { return nil }
        var index = 0
        while index + 4 < bytes.count {
            if bytes[index] == 0x03, bytes[index + 1] == 0x82 {
                let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
                let start = index + 5 // 跳过 03 82 ll ll 00
                let end = min(start + length - 1, bytes.count)
                guard start < end else { return nil }
                return start..<end
            }
            index += 1
        }
        return nil
    }
}
