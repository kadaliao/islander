import AppKit
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "builtin")

/// 下载进度：订阅「下载」文件夹里别的 App 向系统报告的文件进度。
///
/// Safari、Chrome 这些 App 下载时会给文件发布一个进度（访达在文件图标上画的进度条、程序坞里「下载」
/// 上面的进度条用的就是它）。这里订阅「下载」这个文件夹，系统把里面每个文件的进度转过来：
/// 对方报一次，系统通知一次。岛民不轮询，也不去读文件夹里的东西。
///
/// 下完没有：进度结束时看它的字节数到头没有，没到头的是取消或者断了，不提示。
/// 下完以后叫什么：下载中的文件用的是临时的名字。Safari 的是"本名.download"，去掉后缀就是本名；
/// Chrome 的常常是"Unconfirmed 123456.crdownload"，看不出本名，但它下完后会向全系统广播一条
/// "这个文件下完了"（程序坞里「下载」跳一下靠的就是它），里面是文件最后的路径：这种等一等这条广播。
///
/// 「下载」是个链接（比如指到外置硬盘上）时，有的 App 按链接的路径报（Chrome），有的按它指向的
/// 真实路径报（Safari），系统只按字面对路径，所以两个路径都订阅。
@MainActor
final class DownloadActivity {
    static let shared = DownloadActivity()
    static let prefix = "download-"

    /// 同时挂在岛上的下载最多这么多个，其余的等前面的下完再挂
    private static let maxShown = 3
    /// 开始后过这么久还没下完才挂出来：一闪而过的小文件不打扰
    private static let showDelay: TimeInterval = 1.2
    /// 对方报得再勤，进度条每秒最多跟这么几次，文字每秒一次
    private static let progressInterval: TimeInterval = 0.25
    private static let textInterval: TimeInterval = 1
    /// 进度结束后，等"这个文件下完了"的广播最多等这么久
    private static let finishedWait: TimeInterval = 3
    /// 几个文件在这么短的时间里先后下完：合成一条提示
    private static let mergeWindow: TimeInterval = 4
    static let finishedBroadcast = "com.apple.DownloadFileFinished"

    private final class Item {
        let id: String
        /// 对方那个进度在本进程里的替身
        let progress: Progress
        let started = Date()
        var observation: NSKeyValueObservation?
        var path: String?
        var shown = false
        /// 用户在岛上把它关掉了：不再挂出来，下完也不提示
        var hidden = false
        /// 已经约了一次刷新
        var pending = false
        var lastText = Date.distantPast

        init(id: String, progress: Progress) {
            self.id = id
            self.progress = progress
        }
    }

    /// 挂在岛上的一个下载结束了，在等广播告诉它最后叫什么
    private struct Ending {
        let id: String
        /// 下载时用的临时路径
        let partial: URL?
        /// 字节数到头了。没到头的（没报总大小的那种）只有等到广播才算下完
        let finished: Bool
        let timeout: Task<Void, Never>
    }

    private var subscribers: [Any] = []
    /// 「下载」文件夹，链接解析之后的路径
    private var folder: URL?
    private var receiver: BroadcastReceiver?
    private var endings: [Ending] = []
    /// 广播比进度结束先到的：记两秒
    private var early: [(url: URL, at: Date)] = []
    /// 上一条"下载完成"的提示
    private var lastNotice: (id: String, at: Date, count: Int)?
    private var items: [String: Item] = [:]
    /// 出现的先后
    private var order: [String] = []
    private var counter = 0

    private init() {}

    // MARK: - 开关

    func apply() {
        let enabled = AppSettings.shared.isActive(.downloads)
        if enabled, subscribers.isEmpty {
            guard let nominal = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
            let resolved = nominal.resolvingSymlinksInPath()
            folder = resolved
            receiver = BroadcastReceiver(names: [Self.finishedBroadcast]) { _, path, _ in
                guard let path else { return }
                DownloadActivity.shared.fileFinished(URL(fileURLWithPath: path))
            }
            let folders = nominal.standardizedFileURL.path == resolved.path ? [resolved] : [nominal, resolved]
            subscribers = folders.map { folder in
                // 系统在主线程上叫这两个闭包（NSProgress.h 里写明的）
                Progress.addSubscriber(forFileURL: folder) { progress in
                    MainActor.assumeIsolated {
                        guard let id = DownloadActivity.shared.published(progress) else { return nil }
                        return { MainActor.assumeIsolated { DownloadActivity.shared.unpublished(id) } }
                    }
                }
            }
        } else if !enabled, !subscribers.isEmpty {
            let subscribers = self.subscribers
            self.subscribers = []
            receiver = nil
            for ending in endings { ending.timeout.cancel() }
            endings = []
            early = []
            // 取消订阅时系统会把每个进度的"结束"闭包都叫一遍：先把账清掉，免得当成下载完成
            let gone = items.values
            items.removeAll()
            order.removeAll()
            for item in gone {
                item.observation?.invalidate()
                if item.shown { ActivityCenter.shared.remove(id: item.id, client: BuiltinActivities.client) }
            }
            for subscriber in subscribers { Progress.removeSubscriber(subscriber) }
        }
    }

    // MARK: - 系统通知过来的

    /// 「下载」文件夹里有个文件开始有进度了。返回给它起的活动 id；不管的返回 nil
    private func published(_ progress: Progress) -> String? {
        guard !subscribers.isEmpty, Self.isDownload(progress) else { return nil }
        // 同一个文件有时会被报两次；路径统一成链接解析之后的
        let path = Self.fileURL(of: progress)?.resolvingSymlinksInPath().path
        if let path, items.values.contains(where: { $0.path == path }) { return nil }

        counter += 1
        let id = "\(Self.prefix)\(counter)"
        let item = Item(id: id, progress: progress)
        item.path = path
        items[id] = item
        order.append(id)
        // 进度变化不保证在主线程上通知
        item.observation = progress.observe(\.fractionCompleted) { _, _ in
            DispatchQueue.main.async { DownloadActivity.shared.changed(id) }
        }
        // 没有进度变化也要到点看一眼该不该挂出来
        Task {
            try? await Task.sleep(for: .seconds(Self.showDelay))
            self.refresh(id)
        }
        return id
    }

    private func unpublished(_ id: String) {
        guard let item = items.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        item.observation?.invalidate()

        let progress = item.progress
        let finished = progress.isFinished || (progress.totalUnitCount > 0 && progress.completedUnitCount >= progress.totalUnitCount)
        log.debug("下载结束 \(id, privacy: .public) 到头=\(finished) 取消=\(progress.isCancelled) 挂着=\(item.shown)")
        if item.shown {
            ActivityCenter.shared.remove(id: id, client: BuiltinActivities.client)
            // 没报总大小的下载看不出到没到头，也等一等广播；报了总大小又没到头的是断了
            if !progress.isCancelled, finished || progress.totalUnitCount <= 0 {
                ended(id: id, partial: Self.fileURL(of: progress) ?? item.path.map { URL(fileURLWithPath: $0) }, finished: finished)
            }
        }
        // 腾出了位置：排在后面的可以挂出来了
        for waiting in order { refresh(waiting) }
    }

    private func changed(_ id: String) {
        guard let item = items[id], !item.pending else { return }
        item.pending = true
        Task {
            try? await Task.sleep(for: .seconds(Self.progressInterval))
            self.items[id]?.pending = false
            self.refresh(id)
        }
    }

    /// 用户在岛上把这个下载关掉了
    func dismissed(_ id: String, reason: String) {
        guard let item = items[id] else { return }
        item.shown = false
        if reason == "user" { item.hidden = true }
    }

    // MARK: - 往岛上放

    private func refresh(_ id: String) {
        guard let item = items[id], !item.hidden else { return }
        let progress = item.progress
        let now = Date()
        if item.path == nil { item.path = Self.fileURL(of: progress)?.resolvingSymlinksInPath().path }

        if !item.shown {
            guard now.timeIntervalSince(item.started) >= Self.showDelay - 0.05,
                  progress.isIndeterminate || progress.fractionCompleted < 0.97,
                  items.values.lazy.filter(\.shown).count < Self.maxShown
            else { return }
            var patch = ActivityPatch()
            patch.icon = .set(.symbol("arrow.down.circle.fill"))
            patch.tint = .set(IslandTint(red: 0.04, green: 0.52, blue: 1))
            fill(&patch, from: item, text: true)
            guard (try? ActivityCenter.shared.show(id: id, patch: patch, client: BuiltinActivities.client)) != nil else { return }
            item.shown = true
            item.lastText = now
            return
        }

        var patch = ActivityPatch()
        // 到头的那一下文字也跟上，免得进度条满了字还停在上一秒
        let text = now.timeIntervalSince(item.lastText) >= Self.textInterval || progress.fractionCompleted >= 1
        fill(&patch, from: item, text: text)
        if text { item.lastText = now }
        try? ActivityCenter.shared.update(id: id, patch: patch, client: BuiltinActivities.client)
    }

    /// 进度每次都填；文字（文件名、大小、速度）隔一阵才填一次
    private func fill(_ patch: inout ActivityPatch, from item: Item, text: Bool) {
        let progress = item.progress
        if progress.isIndeterminate {
            patch.indeterminate = .set(true)
        } else {
            patch.indeterminate = .set(false)
            patch.progress = .set(min(max(progress.fractionCompleted, 0), 1))
        }
        guard text else { return }
        let url = Self.fileURL(of: progress)
        patch.title = .set(url.map(Self.displayName) ?? "正在下载")
        if let url { patch.url = .set(url) }

        // 文件类的进度以字节计
        let sized = progress.kind == .file && progress.totalUnitCount > 0 && !progress.isIndeterminate
        var details: [String] = []
        if sized {
            details.append("\(Self.bytes(progress.completedUnitCount)) / \(Self.bytes(progress.totalUnitCount))")
        }
        if let remaining = progress.estimatedTimeRemaining, remaining.isFinite, remaining > 0 {
            details.append("剩 \(Self.duration(remaining))")
        }
        patch.subtitle = details.isEmpty ? .set("正在下载") : .set(details.joined(separator: " · "))

        if let throughput = progress.throughput, throughput > 0 {
            patch.status = .set("\(Self.bytes(Int64(throughput)))/s")
        } else if !progress.isIndeterminate {
            patch.status = .set("\(Int((progress.fractionCompleted * 100).rounded(.down)))%")
        } else {
            patch.status = .clear
        }
    }

    // MARK: - 下完了

    /// 挂在岛上的一个下载的进度结束了（不是取消）
    private func ended(id: String, partial: URL?, finished: Bool) {
        // 到头了，临时名字里也看得出本名：这就是下完了
        if finished, let partial, !Self.isPlaceholder(Self.strippedName(partial)) {
            return announce(final: nil, partial: partial)
        }
        let now = Date()
        early.removeAll { now.timeIntervalSince($0.at) > 2 }
        if let index = early.firstIndex(where: { Self.claims($0.url, partial: partial) }) {
            return announce(final: early.remove(at: index).url, partial: partial)
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(Self.finishedWait))
            guard !Task.isCancelled, let index = self.endings.firstIndex(where: { $0.id == id }) else { return }
            let ending = self.endings.remove(at: index)
            if ending.finished { self.announce(final: nil, partial: ending.partial) }
        }
        endings.append(Ending(id: id, partial: partial, finished: finished, timeout: timeout))
    }

    /// 系统广播：这个文件下完了
    private func fileFinished(_ url: URL) {
        guard let folder, url.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.path else { return }
        if let index = endings.firstIndex(where: { Self.claims(url, partial: $0.partial) }) {
            let ending = endings.remove(at: index)
            ending.timeout.cancel()
            announce(final: url, partial: ending.partial)
        } else if items.values.contains(where: { $0.shown && Self.claims(url, partial: $0.path.map { URL(fileURLWithPath: $0) }) }) {
            // 它的进度还没结束：先记着
            early.append((url, Date()))
        }
    }

    /// 这个下完的文件是不是那个下载。临时名字是"Unconfirmed 123456"的对不上名字，来一个认一个
    private static func claims(_ final: URL, partial: URL?) -> Bool {
        guard let partial else { return true }
        let name = strippedName(partial)
        return isPlaceholder(name) || name == final.lastPathComponent
    }

    /// final：广播给的最后的路径。没等到广播时只有下载时的临时路径
    private func announce(final: URL?, partial: URL?) {
        var name: String?
        var target: URL?
        if let final {
            name = final.lastPathComponent
            target = final
        } else if let partial {
            let stripped = Self.strippedName(partial)
            if !Self.isPlaceholder(stripped) {
                // 下完以后文件改回本名。这时也许还没改完，不去看它在不在：用户点的时候才用得上
                name = stripped
                target = partial.deletingLastPathComponent().appendingPathComponent(stripped)
            }
        }
        let now = Date()
        let client = BuiltinActivities.client

        // 前后脚下完的：改上一条，不再弹一条新的
        if let last = lastNotice, now.timeIntervalSince(last.at) < Self.mergeWindow {
            var patch = ActivityPatch()
            patch.title = .set("\(last.count + 1) 个文件下载完成")
            patch.subtitle = name.map { .set($0) } ?? .clear
            patch.url = folder.map { .set($0) } ?? .clear
            patch.duration = .set(Self.mergeWindow)
            patch.banner = Self.mergeWindow
            if (try? ActivityCenter.shared.update(id: last.id, patch: patch, client: client)) != nil {
                lastNotice = (last.id, now, last.count + 1)
                return
            }
        }

        var patch = ActivityPatch()
        patch.title = .set("下载完成")
        patch.subtitle = name.map { .set($0) } ?? .clear
        patch.icon = .set(.symbol("checkmark.circle.fill"))
        patch.tint = .set(IslandTint(red: 0.19, green: 0.82, blue: 0.35))
        // 点一下在访达里指给用户看；不知道是哪个文件就打开「下载」文件夹
        if let url = target ?? folder { patch.url = .set(url) }
        if let id = try? ActivityCenter.shared.notify(patch: patch, client: client) {
            lastNotice = (id, now, 1)
        }
    }

    // MARK: - 小工具

    /// 只管下载、接收（隔空投送）和下载后的解压。拷贝、上传之类的不算
    private static func isDownload(_ progress: Progress) -> Bool {
        // 替身上的 fileOperationKind 有时还没同步过来，直接看 userInfo
        let kind = progress.fileOperationKind ?? (progress.userInfo[.fileOperationKindKey] as? Progress.FileOperationKind)
        guard let kind else { return false }
        return kind == .downloading || kind == .receiving || kind == .decompressingAfterDownloading
    }

    /// 这个进度说的是哪个文件。替身刚到手时 fileURL 可能还没同步过来，userInfo 里有
    private static func fileURL(of progress: Progress) -> URL? {
        progress.fileURL ?? (progress.userInfo[.fileURLKey] as? URL)
    }

    /// 下载中的文件带着临时的后缀
    private static let partialSuffixes: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]

    private static func strippedName(_ url: URL) -> String {
        partialSuffixes.contains(url.pathExtension.lowercased()) ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    /// Chrome 在定下文件名之前先用"Unconfirmed 123456"；要检查安全性的文件（zip、dmg……）会一直用到下完
    private static func isPlaceholder(_ name: String) -> Bool {
        name.isEmpty || name.hasPrefix("Unconfirmed ")
    }

    private static func displayName(_ url: URL) -> String {
        let name = strippedName(url)
        return isPlaceholder(name) ? "正在下载" : name
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: "\(max(Int(seconds.rounded()), 1)) 秒"
        case ..<3600: "\(Int((seconds / 60).rounded())) 分钟"
        default: "\(Int((seconds / 3600).rounded())) 小时"
        }
    }
}
