import Foundation

/// 收别的 App 向全系统发的广播（distributed notification）：播放器换歌、浏览器下完一个文件……
///
/// 岛民不是前台 App，系统默认把广播攒着，等它到前台才给。这里登记成"立刻送来"，
/// 这个选项只有 selector 这种登记方式才有，所以要一个 NSObject 来收。
final class BroadcastReceiver: NSObject {
    /// 广播的名字、附带的对象（是字符串的话）、附带内容里是字符串的那些项。在主线程上叫
    private let handler: @MainActor (String, String?, [String: String]) -> Void

    init(names: [String], handler: @escaping @MainActor (String, String?, [String: String]) -> Void) {
        self.handler = handler
        super.init()
        for name in names {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(received(_:)), name: Notification.Name(name),
                object: nil, suspensionBehavior: .deliverImmediately
            )
        }
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func received(_ note: Notification) {
        let name = note.name.rawValue
        let object = note.object as? String
        var strings: [String: String] = [:]
        for (key, value) in note.userInfo ?? [:] {
            if let key = key as? String, let value = value as? String { strings[key] = value }
        }
        let handler = self.handler
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(name, object, strings) }
        }
    }
}
