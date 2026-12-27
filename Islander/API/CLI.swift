import Foundation

/// 岛民的命令行：岛民自己的可执行文件带着命令启动时就是它，往正在运行的岛民发消息。
///
///     /Applications/Islander.app/Contents/MacOS/Islander notify "构建成功" --effect confetti
///
/// 给它起个短名字更顺手：`sudo ln -sf /Applications/Islander.app/Contents/MacOS/Islander /usr/local/bin/islander`
enum IslanderCLI {
    private static let commands: Set<String> = [
        "show", "update", "end", "notify", "effect", "run", "timer", "list", "listen", "raw", "path",
        "help", "--help", "-h", "version", "--version",
    ]

    private struct UsageError: Error {
        let message: String
    }

    /// 带着命令启动的：当命令行用，返回退出码；不是的话返回 nil，照常启动 App
    static func runIfRequested(_ arguments: [String]) -> Int32? {
        guard arguments.count > 1, commands.contains(arguments[1]) else {
            // 从 App 包里正常启动的：照常启动 App。
            // 通过符号链接（islander）启动的认不出自己的 App 包，不能当 App 跑：一定是想用命令行，告诉他怎么用
            guard Bundle.main.bundleIdentifier == nil else { return nil }
            if arguments.count > 1 { fputs("islander: 不认识的命令 \(arguments[1])\n", stderr) }
            fputs(usage + "\n", stderr)
            return 64
        }
        do {
            return try run(arguments[1], Array(arguments.dropFirst(2)))
        } catch let error as UsageError {
            fputs("islander: \(error.message)\n用 islander help 看用法\n", stderr)
            return 64
        } catch let error as IslanderError {
            fputs("islander: \(error.message)\n", stderr)
            // 69：服务不可用（岛民没在运行）
            return error.code == .notRunning ? 69 : 1
        } catch {
            fputs("islander: \(error)\n", stderr)
            return 1
        }
    }

    /// 自己所在的 App 包的 Info.plist。通过符号链接启动时 Bundle.main 认不出 App 包，顺着真实路径去找
    private static var appInfo: [String: Any]? {
        if let info = Bundle.main.infoDictionary, info["CFBundleShortVersionString"] != nil { return info }
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        // …/Islander.app/Contents/MacOS/Islander
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: bundle)?.infoDictionary
    }

    private static func run(_ command: String, _ arguments: [String]) throws -> Int32 {
        switch command {
        case "help", "--help", "-h":
            print(usage)
            return 0
        case "version", "--version":
            print(appInfo?["CFBundleShortVersionString"] as? String ?? "?")
            return 0
        case "path":
            print(Islander.socketPath)
            return 0
        case "run":
            return try runCommand(arguments)
        default:
            break
        }

        let options = try Options(arguments)
        switch command {
        case "show":
            let id = try options.requireID()
            var fields = options.fields
            fields["type"] = "show"
            // 命令行发完就退出了：活动默认留着；--wait 时连接一直在，就跟着连接走
            if fields["detached"] == nil, !options.wait { fields["detached"] = true }
            let connection = try connect(options)
            try connection.request(fields)
            if options.wait { return try wait(on: connection, for: id) }

        case "update":
            _ = try options.requireID()
            var fields = options.fields
            fields["type"] = "update"
            try connect(options).request(fields)

        case "end":
            _ = try options.requireID()
            var fields = options.fields
            fields["type"] = "end"
            try connect(options).request(fields)

        case "notify":
            var fields = options.fields
            fields["type"] = "notify"
            if fields["title"] == nil, let title = options.positional.first { fields["title"] = title }
            if fields["subtitle"] == nil, options.positional.count > 1 { fields["subtitle"] = options.positional[1] }
            guard fields["title"] != nil else { throw UsageError(message: "notify 要一个标题：islander notify \"构建成功\"") }
            try connect(options).request(fields)

        case "effect":
            guard let name = options.positional.first else { throw UsageError(message: "effect 要一个名字：pulse / shake / confetti") }
            try connect(options).request(["type": "effect", "name": name])

        case "timer":
            guard let text = options.positional.first, let seconds = duration(text), seconds > 0 else {
                throw UsageError(message: "timer 要一个时长：islander timer 5m \"泡面\"（90、45s、5m、1h30m、2:30 都行）")
            }
            var fields = options.fields
            let id = fields["id"] as? String ?? "timer-\(UUID().uuidString.prefix(6).lowercased())"
            fields["type"] = "show"
            fields["id"] = id
            fields["title"] = fields["title"] ?? (options.positional.count > 1 ? options.positional[1] : "计时器")
            fields["symbol"] = fields["symbol"] ?? "timer"
            fields["tint"] = fields["tint"] ?? "orange"
            fields["timer"] = ["in": seconds]
            fields["detached"] = true
            fields["ttl"] = seconds + 120
            try connect(options).request(fields)
            print(id)

        case "list":
            let reply = try connect(options).request(["type": "list"])
            for activity in reply["activities"] as? [[String: Any]] ?? [] {
                printJSON(activity)
            }

        case "listen":
            let connection = try connect(options)
            try connection.request(["type": "subscribe"])
            while let message = try connection.receive() {
                printJSON(message)
            }

        case "raw":
            let connection = try IslanderConnection()
            while let line = readLine() {
                guard !line.isEmpty else { continue }
                guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                    fputs("islander: 不是 JSON 对象：\(line.prefix(80))\n", stderr)
                    continue
                }
                try connection.send(message)
                while let reply = try connection.receive(timeout: 0) { printJSON(reply) }
            }
            // 标准输入读完了：等一下最后几条回复
            while let reply = try connection.receive(timeout: 0.3) { printJSON(reply) }

        default:
            throw UsageError(message: "不认识的命令 \(command)")
        }
        return 0
    }

    // MARK: - 连接

    private static func connect(_ options: Options) throws -> IslanderConnection {
        let connection = try IslanderConnection()
        var hello: [String: Any] = ["type": "hello", "version": Islander.protocolVersion]
        hello["app"] = options.app
        hello["name"] = options.name
        try connection.request(hello)
        return connection
    }

    /// `show --wait`：连接不断，把事件打出来，直到这个活动没了
    private static func wait(on connection: IslanderConnection, for id: String) throws -> Int32 {
        while let message = try connection.receive() {
            printJSON(message)
            if message["type"] as? String == "dismissed", message["id"] as? String == id { break }
        }
        return 0
    }

    private static func printJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: tidied(object), options: [.sortedKeys]) else { return }
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }

    /// 小数照 Swift 的写法输出（0.4），不然 JSONSerialization 会写成 0.40000000000000002
    private static func tidied(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            return dictionary.mapValues(tidied)
        case let array as [Any]:
            return array.map(tidied)
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID() && CFNumberIsFloatType(number):
            return NSDecimalNumber(string: "\(number.doubleValue)")
        default:
            return value
        }
    }

    // MARK: - run

    /// 运行一条命令：跑的时候岛上挂着它（带计时），跑完弹出成功或失败。岛民没在运行时照样运行命令
    private static func runCommand(_ arguments: [String]) throws -> Int32 {
        let split = arguments.firstIndex(of: "--")
        let options = try Options(Array(arguments[..<(split ?? 0)]))
        let command = Array(arguments[(split.map { $0 + 1 } ?? 0)...])
        guard !command.isEmpty else { throw UsageError(message: "run 后面要跟命令：islander run -- make build") }

        let name = options.fields["title"] as? String ?? (command[0] as NSString).lastPathComponent
        let id = "run-\(getpid())"
        let connection = try? connect(options)
        var fields = options.fields
        fields["type"] = "show"
        fields["id"] = id
        fields["title"] = name
        fields["subtitle"] = fields["subtitle"] ?? String(command.joined(separator: " ").prefix(120))
        fields["symbol"] = fields["symbol"] ?? "terminal.fill"
        fields["stopwatch"] = true
        fields["effect"] = nil
        _ = try? connection?.request(fields)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        let started = Date()
        try process.run()
        process.waitUntilExit()
        let status = process.terminationStatus
        let elapsed = spoken(Date().timeIntervalSince(started))

        if let connection {
            _ = try? connection.request(["type": "end", "id": id])
            var result: [String: Any] = ["type": "notify"]
            if status == 0 {
                result["title"] = "\(name) 完成"
                result["subtitle"] = "用时 \(elapsed)"
                result["symbol"] = "checkmark.circle.fill"
                result["tint"] = "green"
                result["effect"] = options.fields["effect"] ?? "pulse"
            } else {
                result["title"] = "\(name) 失败"
                result["subtitle"] = "退出码 \(status) · 用时 \(elapsed)"
                result["symbol"] = "xmark.octagon.fill"
                result["tint"] = "red"
                result["effect"] = "shake"
            }
            _ = try? connection.request(result)
        }
        return status
    }

    private static func spoken(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        if total < 3600 { return "\(total / 60) 分 \(total % 60) 秒" }
        return "\(total / 3600) 小时 \(total % 3600 / 60) 分"
    }

    /// 90、45s、5m、1h30m、2:30、1:02:03
    private static func duration(_ text: String) -> Double? {
        if let seconds = Double(text) { return seconds }
        if text.contains(":") {
            let parts = text.split(separator: ":").map { Double($0) }
            guard parts.count <= 3, !parts.contains(nil) else { return nil }
            return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
        }
        var total = 0.0
        var number = ""
        for character in text.lowercased() {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            guard let value = Double(number) else { return nil }
            switch character {
            case "h": total += value * 3600
            case "m": total += value * 60
            case "s": total += value
            default: return nil
            }
            number = ""
        }
        return number.isEmpty ? total : nil
    }

    // MARK: - 选项

    private struct Options {
        /// 协议里的字段
        var fields: [String: Any] = [:]
        var positional: [String] = []
        var app: String?
        var name: String?
        var wait = false

        private static let strings: [String: String] = [
            "--id": "id", "--title": "title", "--subtitle": "subtitle", "--status": "status",
            "--symbol": "symbol", "--image": "image", "--app-icon": "appIcon", "--emoji": "emoji",
            "--tint": "tint", "--leading": "leading", "--trailing": "trailing", "--effect": "effect", "--url": "url",
        ]
        private static let numbers: [String: String] = [
            "--progress": "progress", "--priority": "priority", "--duration": "duration", "--ttl": "ttl",
            "--countdown": "countdown", "--after": "after",
        ]
        private static let flags: [String: String] = [
            "--indeterminate": "indeterminate", "--stopwatch": "stopwatch", "--detached": "detached",
        ]

        init(_ arguments: [String]) throws {
            var index = 0
            func value(for option: String) throws -> String {
                index += 1
                guard index < arguments.count else { throw UsageError(message: "\(option) 后面要跟一个值") }
                return arguments[index]
            }
            while index < arguments.count {
                let argument = arguments[index]
                if let key = Self.strings[argument] {
                    fields[key] = try value(for: argument)
                } else if let key = Self.numbers[argument] {
                    let text = try value(for: argument)
                    // 时长可以写 5m、2:30
                    guard let number = Double(text) ?? (key == "progress" ? nil : IslanderCLI.duration(text)) else {
                        throw UsageError(message: "\(argument) 要一个数字，给的是 \(text)")
                    }
                    fields[key] = key == "priority" ? Int(number) : number
                } else if let key = Self.flags[argument] {
                    fields[key] = true
                } else if argument == "--banner" {
                    // 后面可以跟秒数
                    if index + 1 < arguments.count, let seconds = Double(arguments[index + 1]) {
                        fields["banner"] = seconds
                        index += 1
                    } else {
                        fields["banner"] = true
                    }
                } else if argument == "--action" {
                    // id=标题[=URL]
                    let parts = try value(for: argument).split(separator: "=", maxSplits: 2).map(String.init)
                    guard parts.count >= 2 else { throw UsageError(message: "--action 的写法是 id=标题 或者 id=标题=URL") }
                    var action: [String: Any] = ["id": parts[0], "title": parts[1]]
                    if parts.count > 2 { action["url"] = parts[2] }
                    fields["actions"] = (fields["actions"] as? [[String: Any]] ?? []) + [action]
                } else if argument == "--clear" {
                    fields[try value(for: argument)] = NSNull()
                } else if argument == "--json" {
                    let text = try value(for: argument)
                    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                        throw UsageError(message: "--json 后面要跟一个 JSON 对象")
                    }
                    fields.merge(object) { _, new in new }
                } else if argument == "--app" {
                    app = try value(for: argument)
                } else if argument == "--name" {
                    name = try value(for: argument)
                } else if argument == "--wait" {
                    wait = true
                } else if argument.hasPrefix("--") {
                    throw UsageError(message: "不认识的选项 \(argument)")
                } else {
                    positional.append(argument)
                }
                index += 1
            }
        }

        func requireID() throws -> String {
            guard let id = fields["id"] as? String, !id.isEmpty else { throw UsageError(message: "要用 --id 指明是哪个活动") }
            return id
        }
    }

    private static let usage = """
        岛民命令行：往灵动岛上放东西（岛民要在运行）

        用法：islander <命令> [选项]

          show     显示一个活动（同一个 id 再 show 是整个替换）
                     islander show --id build --title "正在构建" --symbol hammer.fill --progress 0.2
          update   只改给了的字段
                     islander update --id build --progress 0.6 --status "3/5"
          end      结束活动
                     islander end --id build
          notify   弹一条临时通知，几秒后自己消失
                     islander notify "构建成功" "用时 42 秒" --symbol checkmark.circle.fill --effect confetti
          effect   只放一次特效：pulse / shake / confetti
                     islander effect confetti
          run      运行一条命令：跑的时候岛上挂着计时，跑完弹出成功或失败（退出码照传）
                     islander run -- make build
          timer    倒计时，到点时岛自己弹出来
                     islander timer 5m "泡面"
          list     列出自己名下的活动
          listen   一直连着，把事件（点了按钮、被关掉……）一行一条 JSON 打出来
          raw      把标准输入里的 JSON 行原样发给岛民，打出回复
          path     打出套接字路径

        内容：
          --id ID              活动的名字（show / update / end 必须给）
          --title 文字         --subtitle 文字       --status 短文字（"12 MB/s"）
          --symbol 名字        SF Symbol            --emoji 🎉
          --image 路径         图片文件              --app-icon BUNDLE_ID
          --tint 颜色          #FF9F0A，或者 red orange yellow green mint teal cyan blue indigo purple pink white gray
          --progress 0..1      --indeterminate       不知道进度，转圈
          --countdown 时长     倒计时（90、5m、2:30） --stopwatch           正计时
          --leading 槽位       --trailing 槽位       收起时刘海两侧放什么：
                               auto icon progress spinner bars dot timer status none
          --effect 名字        持续的：glow border rainbow shimmer；一次性的：pulse shake confetti
          --action id=标题[=URL]   卡片上的按钮，最多 3 个；点了会打开 URL，listen 也能收到
          --url URL            点卡片时打开
          --clear 字段         把某个字段清掉

        行为：
          --banner [秒]        让岛自己展开亮一下
          --duration 时长      过这么久自己结束
          --priority -1|0|1    谁排前面
          --ttl 时长           命令行放的活动默认留着，超过这么久没更新就过期（默认 10 分钟）
          --after 时长         end：过这么久才拿掉
          --wait               show：不退出，打出事件，直到活动没了（Ctrl-C 时活动跟着消失）
          --app 名字           活动归在谁名下（默认 cli）   --name 显示的名字
          --json '{…}'         直接给协议里的字段

        退出码：0 成功；64 用法不对；69 岛民没在运行；1 其他错误（被拒绝、超时）。run 返回命令自己的退出码。
        """
}
