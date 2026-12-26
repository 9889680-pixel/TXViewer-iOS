import Foundation
import CryptoKit
import CommonCrypto

/// 从 box splash 接口获取糖心（txvlog）token。
/// 与 Scriptable 脚本保持同一套逻辑：
///   uuid = md5("/box/api/splash" + time + SALT)
///   GET {base}box/api/splash  (headers: time / uuid / token:"")
///   响应体是 JSON 字符串 -> base64 -> AES-128-CBC(PKCS7) -> gunzip -> JSON
///   data.token 数组中 name 含 txvlog 的 token 即网站登录凭证，格式 U_xxx_用户ID
struct TokenService {
    static let bases: [String] = [
        "http://38.46.10.6:6868/",
        "http://122.10.20.249:6868/",
        "http://168.76.70.26:6868/",
        "http://198.44.248.101:6868/",
        "http://202.95.22.200:6868/"
    ]
    static let signSalt = "1f2b2cd0f9503f960c2ad3f0194b4175"
    static let aesKey = "8992d27bceae2962"
    static let aesIV = "62233532ac9029c6"

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func fetchToken() async throws -> String {
        var lastMessage = "未知错误"
        for base in bases {
            do {
                return try await fetchToken(base: base)
            } catch {
                lastMessage = error.localizedDescription
            }
        }
        throw Failure(message: "所有线路均失败：\(lastMessage)")
    }

    private static func fetchToken(base: String) async throws -> String {
        let time = Int(Date().timeIntervalSince1970 * 1000)
        let uuid = md5Hex("/box/api/splash\(time)\(signSalt)")
        guard let url = URL(string: base + "box/api/splash") else {
            throw Failure(message: "无效线路地址")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(String(time), forHTTPHeaderField: "time")
        request.setValue(uuid, forHTTPHeaderField: "uuid")
        request.setValue("", forHTTPHeaderField: "token")
        request.setValue("okhttp/4.9.3", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure(message: "线路返回 HTTP \(http.statusCode)")
        }
        let parsed = try JSONSerialization.jsonObject(with: data, options: [.allowFragments])
        guard let base64Text = parsed as? String else {
            throw Failure(message: "线路响应格式异常")
        }
        guard let cipher = Data(base64Encoded: base64Text, options: [.ignoreUnknownCharacters]) else {
            throw Failure(message: "响应 base64 解析失败")
        }
        let plain = try aesDecrypt(cipher)
        let gz = try gunzip(plain)
        let json = try JSONSerialization.jsonObject(with: gz, options: [])
        guard
            let root = json as? [String: Any],
            let dataObj = root["data"] as? [String: Any],
            let list = dataObj["token"] as? [[String: Any]]
        else {
            throw Failure(message: "响应结构异常")
        }
        var found: String?
        for item in list {
            let name = (item["name"] as? String ?? "").lowercased()
            if name.contains("txvlog") {
                found = (item["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        guard let token = found, !token.isEmpty else {
            throw Failure(message: "未找到 txvlog token")
        }
        return token
    }

    // MARK: - 基础算法

    static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func aesDecrypt(_ data: Data) throws -> Data {
        let keyData = Data(aesKey.utf8)
        let ivData = Data(aesIV.utf8)
        let outCapacity = data.count + kCCBlockSizeAES128
        var outData = Data(count: outCapacity)
        var outLength = 0
        let status: CCCryptorStatus = outData.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                keyData.withUnsafeBytes { keyBytes in
                    ivData.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, keyData.count,
                            ivBytes.baseAddress,
                            inBytes.baseAddress, data.count,
                            outBytes.baseAddress, outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw Failure(message: "AES 解密失败(\(status))")
        }
        return outData.prefix(outLength)
    }

    static func gunzip(_ data: Data) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen = 0
        let rc: Int32 = data.withUnsafeBytes { raw -> Int32 in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return tx_gunzip(base, raw.count, &outPtr, &outLen)
        }
        guard rc == 0, let ptr = outPtr else {
            throw Failure(message: "解压失败(\(rc))")
        }
        let result = Data(bytes: ptr, count: outLen)
        free(ptr)
        return result
    }
}