import AppKit
import Observation
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "api")

/// 对外接口在主线程上的那一半：把后台解析好的指令交给活动中心，再把结果回给对方
@MainActor
enum APIRouter {
    /// 按设置开关对外接口
    static func apply() {
        let settings = AppSettings.shared
        if settings.liveActivitiesEnabled && settings.apiEnabled {
            ActivityCenter.shared.sendEvent = { event, connection in
                APIServer.shared.send(event.json, to: connection)
            }
            APIServer.shared.start { batch in
                for request in batch { handle(request) }
            }
        } else {
            APIServer.shared.stop()
        }
    }

    private static func handle(_ request: APIRequest) {
        let center = ActivityCenter.shared
        let client = request.client
        if case .disconnected = request.command {
            return center.connectionClosed(request.connection)
        }
        guard ClientRegistry.shared.admit(client) else {
            return reply(request, error: "blocked: island access is turned off for this app in Islander's settings")
        }

        var result: [String: Any] = ["type": "ok"]
        do {
            switch request.command {
            case .hello:
                result = ["type": "ready", "version": Islander.protocolVersion, "app": client.id,
                          "islander": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""]
            case .show(let id, let patch):
                try center.show(id: id, patch: patch, client: client, connection: request.connection)
            case .update(let id, let patch):
                try center.update(id: id, patch: patch, client: client, connection: request.connection)
            case .end(let id, let after, let patch):
                try center.end(id: id, client: client, after: after, patch: patch)
            case .notify(let patch):
                result["id"] = try center.notify(patch: patch, client: client, connection: request.connection)
            case .effect(let effect):
                center.play(effect)
            case .list:
                result["activities"] = center.activities(of: client.id).map { activity -> [String: Any] in
                    var item: [String: Any] = ["id": activity.key.id, "title": activity.content.title]
                    item["subtitle"] = activity.content.subtitle
                    // 直接放 Double 的话 0.95 会被写成 0.94999999999999996
                    item["progress"] = activity.content.progress.map { NSDecimalNumber(string: String($0)) }
                    return item
                }
            case .subscribe:
                center.subscribe(request.connection, to: client.id)
            case .ping:
                break
            case .invalid(let message):
                throw ActivityError(message: message)
            case .disconnected:
                break
            }
        } catch let error as ActivityError {
            return reply(request, error: error.message)
        } catch {
            return reply(request, error: "\(error)")
        }

        // 没带 seq 的消息不回 ok（对方不关心）；hello 总是回
        if request.seqs.isEmpty {
            if case .hello = request.command { APIServer.shared.send(result, to: request.connection) }
            return
        }
        for seq in request.seqs {
            result["re"] = seq.json
            APIServer.shared.send(result, to: request.connection)
        }
    }

    /// 出错总是回，没带 seq 的也回：对方至少能在连接上看到哪里不对
    private static func reply(_ request: APIRequest, error message: String) {
        var result: [String: Any] = ["type": "error", "message": message]
        if request.seqs.isEmpty {
            return APIServer.shared.send(result, to: request.connection)
        }
        for seq in request.seqs {
            result["re"] = seq.json
            APIServer.shared.send(result, to: request.connection)
        }
    }
}

/// 接进来过的 App：记住名字，用户可以在设置里单独关掉某一个。
///
/// 这里认的是对方自己报的名字（或者按进程认出来的 bundle id），同一个用户下的进程想冒充别人是做得到的：
/// 这是给用户"不想看到某个 App 的内容"用的开关，不是安全边界。套接字本身只有当前用户能连。
@MainActor
@Observable
final class ClientRegistry {
    static let shared = ClientRegistry()

    struct Client: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var allowed = true
        var lastSeen: Date
        var bundlePath: String?
    }

    private(set) var clients: [Client]
    @ObservationIgnored private var icons: [String: NSImage?] = [:]
    @ObservationIgnored private var names: [String: String?] = [:]
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    private static let key = "apiClients"
    /// 名单最多记这么多个 App。名字是对方自己报的：每次换个名字接进来，也不能让名单和设置文件一直长下去
    private static let capacity = 64
    /// 查过图标、名字的标识最多记这么多个，满了就清空重来
    private static let lookupCapacity = 256

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Client].self, from: data) {
            clients = saved
        } else {
            clients = []
        }
    }

    /// 这个 App 能不能往岛上放东西。没见过的记下来，默认允许
    func admit(_ client: ActivityClient) -> Bool {
        guard client.id != ActivityClient.builtin.id else { return true }
        var client = client
        // 只报了 bundle id、没报名字的：用那个 App 自己的名字
        if client.name == client.id, let name = appName(client.id) {
            client = ActivityClient(id: client.id, name: name, bundlePath: client.bundlePath)
        }
        if let index = clients.firstIndex(where: { $0.id == client.id }) {
            var known = clients[index]
            known.name = client.name
            known.bundlePath = client.bundlePath ?? known.bundlePath
            // 每条消息都会问一次，"上次见到"粗略记就行，免得一直写设置
            if Date().timeIntervalSince(known.lastSeen) > 3600 { known.lastSeen = Date() }
            if known != clients[index] {
                clients[index] = known
                saveSoon()
            }
            return known.allowed
        }
        clients.append(Client(id: client.id, name: client.name, lastSeen: Date(), bundlePath: client.bundlePath))
        trim()
        saveSoon()
        return true
    }

    func setAllowed(_ id: String, _ allowed: Bool) {
        guard let index = clients.firstIndex(where: { $0.id == id }), clients[index].allowed != allowed else { return }
        clients[index].allowed = allowed
        save()
        if !allowed { ActivityCenter.shared.removeAll(client: id) }
    }

    func forget(_ id: String) {
        clients.removeAll { $0.id == id }
        icons[id] = nil
        names[id] = nil
        save()
    }

    /// 名单超出容量时，忘掉最久没出现的。用户关掉的那些是用户做过的决定，留到最后才动
    private func trim() {
        while clients.count > Self.capacity {
            let allowed = clients.indices.filter { clients[$0].allowed }
            let candidates = allowed.isEmpty ? Array(clients.indices) : allowed
            guard let oldest = candidates.min(by: { clients[$0].lastSeen < clients[$1].lastSeen }) else { return }
            let id = clients[oldest].id
            clients.remove(at: oldest)
            icons[id] = nil
            names[id] = nil
        }
    }

    /// 某个 App 的图标（bundle id）。找不到返回 nil
    func appIcon(_ identifier: String) -> NSImage? {
        if let cached = icons[identifier] { return cached }
        let icon = appPath(identifier).map { NSWorkspace.shared.icon(forFile: $0) }
        if icons.count >= Self.lookupCapacity { icons.removeAll() }
        icons[identifier] = .some(icon)
        return icon
    }

    /// 这个名字对应的 App 装在哪：先按 bundle id 找装着的 App，找不到再用接进来的那个进程所在的 App
    private func appPath(_ identifier: String) -> String? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) { return url.path }
        if let path = clients.first(where: { $0.id == identifier })?.bundlePath, FileManager.default.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    private func appName(_ identifier: String) -> String? {
        if let cached = names[identifier] { return cached }
        var name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier).map {
            FileManager.default.displayName(atPath: $0.path)
        }
        if let found = name, found.hasSuffix(".app") { name = String(found.dropLast(4)) }
        if names.count >= Self.lookupCapacity { names.removeAll() }
        names[identifier] = .some(name)
        return name
    }

    /// 有 App 接进来引起的变化：攒一会儿一起写。接二连三来新名字时不会每个都写一次设置
    private func saveSoon() {
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// 退出前把还攒着没写的写掉
    func flush() {
        if pendingSave != nil { save() }
    }

    /// 马上写下去。用户在设置里做的改动走这里
    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        if let data = try? JSONEncoder().encode(clients) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
