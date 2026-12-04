// SPDX-License-Identifier: GPL-3.0-or-later

import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import UIKit

@main
@MainActor
struct HikariaIOSApp: App {
    @StateObject private var bridge = BridgeSession()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(bridge)
        }
    }
}

@MainActor
private struct RootView: View {
    @EnvironmentObject private var bridge: BridgeSession
    var body: some View {
        Group {
            if bridge.phase == .online {
                ConversationsView()
            } else {
                NavigationStack {
                    Group {
                        if bridge.phase == .setup { QQSetupView() }
                        else { ConnectionView() }
                    }
                    .navigationTitle("Hikaria")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .tint(Color(red: 0.12, green: 0.47, blue: 0.83))
    }
}

@MainActor
private struct ConnectionView: View {
    @EnvironmentObject private var bridge: BridgeSession
    @AppStorage("bridgeEndpoint") private var previousEndpoint = ""
    @State private var address = ""
    @State private var key = ""
    @State private var remember = true

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(.tint)
                    Text("连接 Bridge").font(.title2.bold())
                    Text(bridge.phase.caption).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
            Section("服务器") {
                TextField("https://bridge.example.com", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Bridge HTTPS 地址")
                SecureField("64 字符十六进制私钥", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Bridge 私钥")
                Toggle("在此设备的钥匙串保存新私钥", isOn: $remember)
            } footer: {
                Text("如果之前保存过此地址的私钥，可以把私钥留空。不要填写 QQ 密码。")
            }
            Section {
                if bridge.connected {
                    Button("断开", role: .destructive) { bridge.disconnect() }
                } else {
                    Button("连接") { connect() }
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("清除此地址保存的私钥", role: .destructive) { bridge.forget(address: address) }
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let notice = bridge.notice {
                Section { Text(notice).font(.footnote) }
            }
        }
        .onAppear { if address.isEmpty { address = previousEndpoint } }
    }

    private func connect() {
        if let url = bridge.connect(address: address, key: key, remember: remember) {
            previousEndpoint = url.absoluteString
            key = ""
        }
    }
}

private struct QRPNG: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in item.data }
    }
}

@MainActor
private struct QQSetupView: View {
    @EnvironmentObject private var bridge: BridgeSession
    @State private var username = ""

    var body: some View {
        Form {
            Section {
                Label("QQ 扫码登录", systemImage: "qrcode")
                    .font(.title3.weight(.semibold))
                    .padding(.vertical, 6)
                TextField("QQ 号", text: $username)
                    .keyboardType(.numberPad)
                    .accessibilityLabel("QQ 号")
                Button(bridge.qrData == nil ? "获取二维码" : "刷新二维码") {
                    bridge.requestQR(username: username)
                }
                .disabled(username.isEmpty || bridge.waitingForQR)
                if bridge.waitingForQR { ProgressView("等待 Bridge 返回二维码") }
            } footer: {
                Text("用手机 QQ 扫码并确认。此版本不接受 QQ 密码。")
            }

            if let data = bridge.qrData, let image = UIImage(data: data) {
                Section {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 270)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("本次 QQ 登录二维码")
                    ShareLink(item: QRPNG(data: data), preview: SharePreview("QQ 登录二维码", image: Image(uiImage: image))) {
                        Label("保存或在另一台设备显示二维码", systemImage: "square.and.arrow.up")
                    }
                    Button("已扫码，检查状态") { bridge.confirmQR() }
                } footer: {
                    Text("二维码仅用于本次登录。请勿发给其他人。")
                }
            }
            if let notice = bridge.notice { Section { Text(notice).font(.footnote) } }
            Section { Button("断开 Bridge", role: .destructive) { bridge.disconnect() } }
        }
        .onAppear { if username.isEmpty { username = bridge.qqNumber } }
    }
}

@MainActor
private struct ConversationsView: View {
    @EnvironmentObject private var bridge: BridgeSession
    @State private var choice: Int?
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $choice) {
                ForEach(filteredRooms) { room in
                    NavigationLink(value: room.id) { RoomRow(room: room) }
                }
                if filteredRooms.isEmpty {
                    Text(search.isEmpty ? "还没有会话" : "没有匹配的会话")
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索会话")
            .navigationTitle("消息")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !bridge.displayName.isEmpty { Text(bridge.displayName) }
                        Button(role: .destructive, action: { bridge.disconnect() }) {
                            Label("断开 Bridge", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("会话设置")
                }
            }
        } detail: {
            if let id = choice, let room = bridge.rooms.first(where: { $0.id == id }) {
                RoomDetail(room: room).id(room.id)
            } else {
                ContentUnavailableView("选择一个会话", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    private var filteredRooms: [BridgeRoom] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return bridge.rooms }
        return bridge.rooms.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }
}

@MainActor
private struct RoomRow: View {
    let room: BridgeRoom

    var body: some View {
        HStack(spacing: 11) {
            Circle()
                .fill(Color.accentColor.opacity(0.14))
                .frame(width: 42, height: 42)
                .overlay {
                    Text(String(room.title.prefix(1)).uppercased())
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if room.id < 0 {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(room.title).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if room.time > 0 {
                        let date = Date(timeIntervalSince1970: Double(room.time) / 1000)
                        Text(date, style: Calendar.current.isDateInToday(date) ? .time : .date)
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 6) {
                    Text(room.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if room.unread > 0 {
                        Text(room.unread > 99 ? "99+" : String(room.unread))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .foregroundStyle(.white)
                            .background(Color.accentColor, in: Capsule())
                            .accessibilityLabel("\(room.unread) 条未读消息")
                    }
                }
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private struct RoomDetail: View {
    @EnvironmentObject private var bridge: BridgeSession
    let room: BridgeRoom
    @State private var draft = ""
    @State private var olderAnchor: String?
    @State private var followsLatest = true

    private var messages: [BridgeMessage] { bridge.histories[room.id] ?? [] }
    private let bottomID = "Hikaria:history-bottom"

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if let first = messages.first, first.time > 0 {
                        Button("加载更早的消息") {
                            olderAnchor = first.id
                            bridge.loadMessages(for: room.id, older: true)
                        }
                        .font(.footnote)
                        .disabled(bridge.loadingRooms.contains(room.id))
                    }
                    if bridge.loadingRooms.contains(room.id) {
                        ProgressView().padding(8)
                    } else if let error = bridge.historyErrors[room.id] {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("重新读取消息") { bridge.loadMessages(for: room.id) }.font(.footnote)
                    } else if messages.isEmpty {
                        Text("暂无消息").foregroundStyle(.secondary).padding()
                    }
                    ForEach(messages) { msg in
                        MessageBubble(message: msg, mine: bridge.isMine(msg)).id(msg.id)
                    }
                    Color.clear.frame(height: 1)
                        .id(bottomID)
                        .onAppear { followsLatest = true }
                        .onDisappear { followsLatest = false }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) {
                if followsLatest && olderAnchor == nil { reader.scrollTo(bottomID, anchor: .bottom) }
            }
            .onChange(of: bridge.loadingRooms.contains(room.id)) { _, loading in
                if !loading, let anchor = olderAnchor {
                    reader.scrollTo(anchor, anchor: .top)
                    olderAnchor = nil
                }
            }
        }
        .navigationTitle(room.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { composer }
        .task { bridge.loadMessages(for: room.id) }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("消息", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
            Button {
                if bridge.sendText(draft, to: room.id) { draft = "" }
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 31))
            }
            .accessibilityLabel("发送消息")
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 4000)
        }
        .frame(maxWidth: 720)
        .padding(.horizontal)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

@MainActor
private struct MessageBubble: View {
    let message: BridgeMessage
    let mine: Bool

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 38) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                if !mine && !message.sender.isEmpty {
                    Text(message.sender).font(.caption.weight(.semibold)).foregroundStyle(.tint)
                }
                Text(message.text)
                    .textSelection(.enabled)
                    .font(.body)
                if !message.timestamp.isEmpty {
                    Text(message.timestamp).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                mine ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 14)
            )
            if !mine { Spacer(minLength: 38) }
        }
    }
}
