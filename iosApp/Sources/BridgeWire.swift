// SPDX-License-Identifier: GPL-3.0-or-later
// Wire behavior follows Hikaria's BridgeClient.kt, BridgeJsonMapper.kt, and
// Ed25519Auth.kt (Copyright 2026 7yunluo), and the Hikaria-Bifrost Bridge.

import CryptoKit
import Foundation

enum BridgeWire {
    enum WireError: LocalizedError {
        case invalidURL, invalidKey, invalidChallenge, sampleKey
        var errorDescription: String? {
            switch self {
            case .invalidURL: return "请输入完整的 HTTPS Bridge 地址，且不要带路径、账号或查询参数。"
            case .invalidKey: return "Bridge 私钥必须是 64 个十六进制字符。"
            case .invalidChallenge: return "Bridge 返回了无法识别的签名挑战。"
            case .sampleKey: return "不要使用公开的 Bridge 示例密钥。"
            }
        }
    }

    static func endpoint(_ value: String) throws -> URL {
        guard var parts = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              parts.port.map({ (1...65535).contains($0) }) ?? true
        else { throw WireError.invalidURL }
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.percentEncodedPath = ""
        if parts.port == 443 { parts.port = nil }
        guard let url = parts.url else { throw WireError.invalidURL }
        return url
    }

    static func seed(_ hex: String) throws -> Data {
        guard let seed = decodeHex(hex.trimmingCharacters(in: .whitespacesAndNewlines), bytes: 32)
        else { throw WireError.invalidKey }
        let publicKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        guard self.hex(publicKey) != "207a067892821e25d770f1fba0c47c11ff4b813e54162ece9eb839e076231ab6"
        else { throw WireError.sampleKey }
        return seed
    }

    static func signature(challenge: String, seed: Data) throws -> String {
        guard let input = decodeHex(challenge, bytes: 16) else { throw WireError.invalidChallenge }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        return hex(try key.signature(for: input))
    }

    static func decodeHex(_ input: String, bytes: Int) -> Data? {
        let ascii = Array(input.utf8)
        guard ascii.count == bytes * 2 else { return nil }
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }
        var result = Data()
        for i in stride(from: 0, to: ascii.count, by: 2) {
            guard let hi = nibble(ascii[i]), let lo = nibble(ascii[i + 1]) else { return nil }
            result.append((hi << 4) | lo)
        }
        return result
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    static func number(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func label(_ value: Any?) -> String { value as? String ?? "" }

    static func qrPNG(_ value: String) -> Data? {
        let prefix = "data:image/png;base64,"
        guard value.hasPrefix(prefix), value.utf8.count <= 524_288,
              let data = Data(base64Encoded: String(value.dropFirst(prefix.count))),
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        else { return nil }
        return data
    }
}

struct BridgeRoom: Identifiable, Hashable {
    let id: Int
    let title: String
    let preview: String
    let time: Int
    let unread: Int

    init?(_ json: [String: Any]) {
        guard let id = BridgeWire.number(json["roomId"]), id != 0 else { return nil }
        self.id = id
        let title = BridgeWire.label(json["roomName"])
        self.title = title.isEmpty ? String(id) : title
        self.preview = BridgeWire.label((json["lastMessage"] as? [String: Any])?["content"])
        self.time = BridgeWire.number(json["utime"]) ?? 0
        self.unread = max(0, BridgeWire.number(json["unreadCount"]) ?? 0)
    }
}

struct BridgeMessage: Identifiable, Hashable {
    let id: String
    let sender: String
    let senderID: Int
    let time: Int
    let timestamp: String
    let text: String

    init?(_ json: [String: Any]) {
        let id = (json["_id"] as? String) ?? BridgeWire.number(json["_id"]).map { String($0) } ?? ""
        guard !id.isEmpty else { return nil }
        self.id = id
        self.sender = BridgeWire.label(json["username"])
        self.senderID = BridgeWire.number(json["senderId"]) ?? 0
        self.time = BridgeWire.number(json["time"]) ?? 0
        self.timestamp = [BridgeWire.label(json["date"]), BridgeWire.label(json["timestamp"])]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let content = BridgeWire.label(json["content"])
        self.text = if json["deleted"] as? Bool == true { "消息已撤回" }
            else if !content.isEmpty { content }
            else if !(json["files"] as? [[String: Any]] ?? []).isEmpty { "[附件，暂不支持预览]" }
            else { "[非文本消息]" }
    }
}
