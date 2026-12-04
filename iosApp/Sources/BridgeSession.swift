// SPDX-License-Identifier: GPL-3.0-or-later
// Protocol derived from Hikaria's BridgeClient.kt / BridgeJsonMapper.kt
// (Copyright 2026 7yunluo), and Hikaria-Bifrost registerSocketHandlers.ts.

import Combine
import Foundation
import SocketIO

@MainActor
final class BridgeSession: ObservableObject {
    enum Phase: Equatable {
        case disconnected, connecting, authenticating, authenticated, setup, online
        var caption: String {
            switch self {
            case .disconnected: return "未连接"
            case .connecting: return "正在连接 Bridge"
            case .authenticating: return "正在验证 Bridge 私钥"
            case .authenticated: return "Bridge 已认证"
            case .setup: return "等待 QQ 扫码登录"
            case .online: return "QQ 已登录"
            }
        }
    }

    @Published private(set) var phase: Phase = .disconnected
    @Published private(set) var notice: String?
    @Published private(set) var rooms: [BridgeRoom] = []
    @Published private(set) var histories: [Int: [BridgeMessage]] = [:]
    @Published private(set) var loadingRooms: Set<Int> = []
    @Published private(set) var historyErrors: [Int: String] = [:]
    @Published private(set) var qrData: Data?
    @Published private(set) var qqNumber = ""
    @Published private(set) var displayName = ""
    @Published private(set) var waitingForQR = false

    private var manager: SocketManager?
    private var activeSocket: SocketIOClient?
    private var sessionSeed: Data?
    private var qrPolling: Task<Void, Never>?
    private var qrLoginPayload: [String: Any]?
    private var qrTimeout: Task<Void, Never>?
    private var protocolCode = 64
    private var existingUsername: Int?
    private var existingStorage = "sqlite"
    private var selfID = 0

    var connected: Bool { phase != .disconnected }
    func isMine(_ message: BridgeMessage) -> Bool { message.sender == "You" || (selfID != 0 && message.senderID == selfID) }

    @discardableResult
    func connect(address: String, key: String, remember: Bool) -> URL? {
        disconnect()
        do {
            let url = try BridgeWire.endpoint(address)
            let raw = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let seed: Data
            if raw.isEmpty {
                guard let saved = try BridgeKeychain.read(endpoint: url) else { throw BridgeWire.WireError.invalidKey }
                seed = saved
            } else {
                seed = try BridgeWire.seed(raw)
                if remember { try BridgeKeychain.save(seed, endpoint: url) }
                else { try BridgeKeychain.remove(endpoint: url) }
            }

            sessionSeed = seed
            let manager = SocketManager(socketURL: url, config: [
                .log(false), .secure(true), .version(.three), .forceWebsockets(true),
                .handleQueue(.main), .reconnects(true), .reconnectAttempts(5),
                .reconnectWait(2), .reconnectWaitMax(10)
            ])
            self.manager = manager
            let socket = manager.defaultSocket
            activeSocket = socket
            subscribe(socket)
            phase = .connecting
            socket.connect(withPayload: nil, timeoutAfter: 15, withHandler: { [weak self, weak socket] in
                MainActor.assumeIsolated {
                    guard let self, let socket, self.activeSocket === socket,
                          self.phase == .connecting || self.phase == .authenticating else { return }
                    self.notice = "连接超时。请核对 HTTPS 地址以及设备的私网连接。"
                    self.disconnect(clearNotice: false)
                }
            })
            return url
        } catch {
            notice = error.localizedDescription
            return nil
        }
    }

    func forget(address: String) {
        do {
            let endpoint = try BridgeWire.endpoint(address)
            disconnect()
            try BridgeKeychain.remove(endpoint: endpoint)
            notice = "已移除此设备上保存的 Bridge 私钥。"
        } catch {
            notice = error.localizedDescription
        }
    }

    func disconnect(clearNotice: Bool = true) {
        stopQR()
        activeSocket?.removeAllHandlers()
        activeSocket = nil
        manager?.disconnect()
        manager = nil
        sessionSeed = nil
        phase = .disconnected
        rooms = []
        histories = [:]
        loadingRooms = []
        historyErrors = [:]
        qqNumber = ""
        displayName = ""
        selfID = 0
        existingUsername = nil
        existingStorage = "sqlite"
        protocolCode = 64
        if clearNotice { notice = nil }
    }

    func requestQR(username: String) {
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .setup, let socket = activeSocket, socket.status == .connected else { return }
        guard clean.utf8.allSatisfy({ (48...57).contains($0) }), clean.count >= 5,
              let number = Int(clean), number > 0, number <= 9_007_199_254_740_991
        else { notice = "请输入有效的 QQ 号。"; return }
        guard existingUsername == nil || existingUsername == number || existingStorage == "sqlite" else {
            notice = "此 Bridge 已配置其他存储。请使用桌面端管理账号和数据库。"
            return
        }
        stopQR()
        notice = nil
        waitingForQR = true
        let payload: [String: Any] = [
            "username": number, "password": "",
            "protocol": protocolCode, "autologin": false, "onlineStatus": 11,
            "storageType": existingStorage, "useNT": true,
        ]
        qrLoginPayload = payload
        socket.emit("login", payload)
        qrTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.waitingForQR else { return }
            self.waitingForQR = false
            self.notice = "Bridge 未返回二维码。请检查服务状态后重试。"
        }
    }

    func confirmQR() {
        guard phase == .setup, qrData != nil, let payload = qrLoginPayload,
              let socket = activeSocket, socket.status == .connected else { return }
        socket.emit("login", payload)
    }

    func loadMessages(for room: Int, older: Bool = false) {
        guard phase == .online, !loadingRooms.contains(room),
              let socket = activeSocket, socket.status == .connected
        else { return }
        var options: [String: Any] = [:]
        if older {
            guard let first = histories[room]?.first, first.time > 0 else { return }
            options["before"] = ["time": first.time, "id": first.id]
        }
        loadingRooms.insert(room)
        historyErrors[room] = nil
        socket.emitWithAck("fetchMessages", room, options).timingOut(after: 20) { [weak self, weak socket] args in
            MainActor.assumeIsolated {
                guard let self, let socket, self.activeSocket === socket else { return }
                self.loadingRooms.remove(room)
                guard let rows = args.first as? [[String: Any]] else {
                    self.historyErrors[room] = "未能读取消息，请重试。"
                    return
                }
                self.merge(room: room, payload: rows)
            }
        }
    }

    @discardableResult
    func sendText(_ text: String, to room: Int) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .online, rooms.contains(where: { $0.id == room }),
              !clean.isEmpty, clean.count <= 4000,
              let socket = activeSocket, socket.status == .connected
        else { return false }
        let payload: [String: Any] = ["roomId": room, "content": clean, "at": [Any]()]
        socket.emit("sendMessage", payload)
        return true
    }

    private func stopQR() {
        qrPolling?.cancel()
        qrTimeout?.cancel()
        qrPolling = nil
        qrTimeout = nil
        qrLoginPayload = nil
        qrData = nil
        waitingForQR = false
    }

    private func startQRPolling() {
        qrPolling?.cancel()
        qrPolling = Task { [weak self] in
            for _ in 0..<24 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.phase == .setup, self.qrData != nil else { return }
                self.confirmQR()
            }
            guard !Task.isCancelled, let self, self.phase == .setup else { return }
            self.stopQR()
            self.notice = "二维码可能已过期，请重新获取。"
        }
    }

    private func on(_ socket: SocketIOClient, _ name: String, _ apply: @escaping @MainActor (BridgeSession, [Any]) -> Void) {
        socket.on(name) { [weak self, weak socket] args, _ in
            MainActor.assumeIsolated {
                guard let self, let socket, self.activeSocket === socket else { return }
                apply(self, args)
            }
        }
    }

    private func subscribe(_ socket: SocketIOClient) {
        on(socket, SocketClientEvent.connect.rawValue) { s, _ in
            s.phase = .authenticating
            s.notice = nil
        }
        on(socket, SocketClientEvent.disconnect.rawValue) { s, _ in
            s.phase = .connecting
            s.stopQR()
            s.loadingRooms = []
        }
        on(socket, SocketClientEvent.reconnectAttempt.rawValue) { s, _ in
            s.phase = .connecting
        }
        on(socket, SocketClientEvent.error.rawValue) { s, _ in
            guard s.phase == .connecting || s.phase == .authenticating else { return }
            s.notice = "Bridge 连接失败。请核对地址、HTTPS 证书和代理规则后重试。"
        }
        on(socket, "requireAuth") { s, args in
            s.phase = .authenticating
            do {
                guard let seed = s.sessionSeed, let challenge = args.first as? String else {
                    throw BridgeWire.WireError.invalidChallenge
                }
                let signature = try BridgeWire.signature(challenge: challenge, seed: seed)
                s.activeSocket?.emit("auth", signature, "main", true)
            } catch {
                s.notice = error.localizedDescription
                s.disconnect(clearNotice: false)
            }
        }
        on(socket, "authSucceed") { s, _ in
            s.phase = .authenticated
            s.notice = nil
        }
        on(socket, "authFailed") { s, _ in
            s.notice = "Bridge 签名验证失败。请核对与服务器公钥对应的私钥。"
            s.disconnect(clearNotice: false)
        }
        on(socket, "requestSetup") { s, args in
            let info = args.first as? [String: Any] ?? [:]
            s.phase = .setup
            s.qqNumber = BridgeWire.number(info["username"]).flatMap { $0 > 0 ? String($0) : nil } ?? ""
            s.existingUsername = BridgeWire.number(info["username"]).flatMap { $0 > 0 ? $0 : nil }
            let suppliedProtocol = BridgeWire.number(info["protocol"]) ?? 64
            s.protocolCode = suppliedProtocol == 0 ? 64 : suppliedProtocol
            let storage = BridgeWire.label(info["storageType"])
            s.existingStorage = storage.isEmpty ? "sqlite" : storage
            // Do not read, keep or echo password/advanced login fields from this event.
        }
        on(socket, "login-qrcodeLogin") { s, args in
            guard s.phase == .setup else { return }
            let needPolling = s.qrData == nil
            s.waitingForQR = false
            s.qrTimeout?.cancel()
            guard let url = args.first as? String, let data = BridgeWire.qrPNG(url) else {
                s.notice = "Bridge 返回了无法识别的二维码。"
                return
            }
            s.qrData = data
            s.notice = nil
            if needPolling { s.startQRPolling() }
        }
        for name in ["login-slider", "login-verify", "login-smsCodeVerify"] {
            on(socket, name) { s, _ in
                s.stopQR()
                s.notice = "QQ 要求额外验证。此预览版只支持扫码；请通过已支持该验证的客户端完成。"
            }
        }
        on(socket, "login-error") { s, _ in
            s.stopQR()
            s.notice = "QQ 登录未完成。请重新获取二维码，按手机 QQ 的提示确认。"
        }
        on(socket, "onlineData") { s, args in
            guard let info = args.first as? [String: Any] else { return }
            s.phase = .online
            s.selfID = BridgeWire.number(info["uin"]) ?? 0
            s.displayName = BridgeWire.label(info["nick"])
            s.notice = nil
            s.stopQR()
        }
        on(socket, "setAllRooms") { s, args in
            let many = args.first as? [[String: Any]] ?? []
            var byID: [Int: BridgeRoom] = [:]
            for room in many.compactMap(BridgeRoom.init) { byID[room.id] = room }
            s.rooms = s.sortRooms(Array(byID.values))
        }
        on(socket, "updateRoom") { s, args in
            guard let info = args.first as? [String: Any], let room = BridgeRoom(info) else { return }
            s.rooms = s.sortRooms(s.rooms.filter { $0.id != room.id } + [room])
        }
        on(socket, "addMessage") { s, args in
            guard let info = args.first as? [String: Any], let room = BridgeWire.number(info["roomId"]),
                  let item = info["message"] as? [String: Any] else { return }
            s.merge(room: room, payload: [item])
        }
        on(socket, "sendMessageFailed") { s, args in
            guard let info = args.first as? [String: Any], let room = BridgeWire.number(info["roomId"]) else { return }
            s.historyErrors[room] = "消息未送达。请检查 QQ 在线状态。"
        }
        on(socket, "setMessages") { s, args in
            guard let info = args.first as? [String: Any], let room = BridgeWire.number(info["roomId"]),
                  let many = info["messages"] as? [[String: Any]] else { return }
            s.merge(room: room, payload: many)
        }
    }

    private func sortRooms(_ rooms: [BridgeRoom]) -> [BridgeRoom] {
        rooms.sorted { $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time }
    }

    private func merge(room: Int, payload: [[String: Any]]) {
        var result = histories[room] ?? []
        var indexes = Dictionary(uniqueKeysWithValues: result.enumerated().map { ($0.element.id, $0.offset) })
        for row in payload {
            guard let message = BridgeMessage(row) else { continue }
            if let index = indexes[message.id] { result[index] = message }
            else {
                indexes[message.id] = result.count
                result.append(message)
            }
        }
        histories[room] = result.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map { $0.element }
    }
}
