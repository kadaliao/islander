# 往岛上放东西：实时活动接口

[English](API.md) · **简体中文**

岛民的岛不只放菜单栏图标。别的 App、脚本、命令行都可以往上面挂「实时活动」：下载进度、计时、
录音状态、构建结果……岛平时收在刘海里，有活动时两侧各伸出一小块；需要提醒时自己弹出来；
鼠标移上去，展开成卡片。

有三种接法，能力一样，挑顺手的：

| 接法 | 适合 |
| --- | --- |
| [命令行](#命令行) | 脚本、终端、CI、快捷指令 |
| [Swift 库 IslanderKit](#swift-库) | Mac App |
| [直接说协议](#协议) | 其他任何语言：连一个套接字，一行一条 JSON |

接进来的 App 只给**数据**（标题、进度、图标……），画由岛民来画。所以不管谁接进来，
岛的样子是统一的，开销也是可预期的（见[性能](#性能)）。

需要岛民 0.3.0 或更新。

## 岛的三种样子

- **收起**：刘海两侧各伸出一小块，左边放图标，右边放状态（进度环、计时、一小段文字）。有多个活动时显示排在最前面的那个。
- **横幅**：岛自己展开一下，亮出一张卡片，几秒后收回去。通知、倒计时到点时用。
- **展开**：鼠标移到岛上，所有活动排成卡片（最多显示 4 张），下面是藏起来的菜单栏图标。卡片上可以有进度条和按钮，可以点，也可以关掉。

没有刘海的 Mac 上，菜单栏正中间那颗虚拟的岛也是一样的。其余外接显示器上的岛平时什么都不画，活动只在鼠标移上去展开后才看得到。

## 命令行

岛民自己的可执行文件带上命令就是命令行，不用另外装东西。起个短名字更顺手：

```sh
sudo ln -sf /Applications/Islander.app/Contents/MacOS/Islander /usr/local/bin/islander
```

`/usr/local/bin` 归系统管，所以要 `sudo`；没有这个目录就先 `sudo mkdir -p /usr/local/bin`。
链到 `PATH` 里别的目录也一样。「设置 › 实时活动」里有个按钮可以拷贝前面那个路径。

```sh
# 一个带进度的活动
islander show --id build --title "正在构建" --symbol hammer.fill --tint orange --progress 0.2
islander update --id build --progress 0.6 --status "3/5"
islander end --id build

# 弹一条通知，几秒后自己消失
islander notify "构建成功" "用时 42 秒" --symbol checkmark.circle.fill --tint green --effect confetti

# 包住一条命令：跑的时候岛上挂着计时，跑完弹出成功或失败；退出码照传
islander run -- make build
islander run --title "跑测试" -- npm test

# 倒计时，到点时岛自己弹出来
islander timer 5m "泡面"

# 带按钮的活动；--wait 会一直等着，把用户点了什么打出来
islander show --id rec --title "正在录音" --symbol mic.fill --tint red \
  --leading bars --stopwatch --action stop=停止 --action pause=暂停 --wait
# {"action":"pause","id":"rec","type":"action"}

# 一直连着，把自己名下所有活动的事件一行一条 JSON 打出来
islander listen
```

`islander help` 列出全部命令和选项。几点说明：

- 命令行发完就退出，所以它放的活动默认**留着**（`detached`），超过 10 分钟没更新就算过期（`--ttl` 可改）。
  `show --wait` 和 `run` 则一直连着，按 Ctrl-C 时活动跟着消失。
- `--app 名字` 决定活动归在谁名下（默认 `cli`）。不同的名字各管各的活动，在设置里也可以单独关掉。
- 时长写 `90`、`45s`、`5m`、`1h30m`、`2:30` 都行。
- 退出码：`0` 成功；`64` 用法不对；`69` 岛民没在运行（或者关掉了这个接口）；`1` 其他错误。
  `run` 返回被包住的命令自己的退出码，岛民没在运行时命令照样跑。

## Swift 库

仓库本身就是一个 Swift 包，库叫 `IslanderKit`（macOS 12 起，没有别的依赖）：

```swift
// Package.swift
dependencies: [.package(url: "https://github.com/kadaliao/islander", from: "0.3.0")],
targets: [.target(name: "MyApp", dependencies: [.product(name: "IslanderKit", package: "islander")])]
```

```swift
import IslanderKit

let island = IslanderClient(app: Bundle.main.bundleIdentifier, name: "我的 App")

// 显示
var export = IslanderActivity(title: "正在导出", subtitle: "演示文稿.key",
                              symbol: "square.and.arrow.up.fill", tint: "teal", progress: 0)
export.actions = [.init(id: "cancel", title: "取消", style: .destructive)]
island.show(id: "export", export)

// 更新：只给变了的字段。可以随便发，不用自己节流
island.update(id: "export", IslanderActivity(status: "3/12", progress: 0.25))

// 用户在岛上做了什么
island.onEvent { event in
    if event.kind == .action, event.action == "cancel" { cancelExport() }
}

// 结束；再弹一条通知
island.end(id: "export")
island.notify(IslanderActivity(title: "导出完成", symbol: "checkmark.circle.fill", tint: "green", effect: .confetti))
```

- 所有方法立刻返回，哪个线程调都行；事件在库自己的后台队列上回调。
- 岛民没在运行时什么也不会发生。活动记在你这边，岛民启动（或者重启）后自动补上。
- 你的 App 退出或者崩溃时连接断开，没设 `detached` 的活动自动从岛上消失，不会留下僵尸。
- 只想发一两条消息的话，`IslanderConnection` 是更底层的同步接口（命令行就是用它写的）。

## 协议

岛民在一个 Unix 域套接字上收发 JSON：

```
~/Library/Application Support/Islander/islander.sock
```

每行一条消息：一个 JSON 对象，UTF-8，以 `\n` 结尾。连上就能发，不用握手。

```sh
echo '{"type":"notify","title":"你好","symbol":"hand.wave.fill"}' \
  | nc -U "$HOME/Library/Application Support/Islander/islander.sock"
```

```python
import json, os, socket

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(os.path.expanduser("~/Library/Application Support/Islander/islander.sock"))
def send(**message):
    s.sendall((json.dumps(message, ensure_ascii=False) + "\n").encode())

send(type="hello", app="com.example.downloader", name="下载器")
send(type="show", id="file-1", title="下载 Xcode.xip", symbol="arrow.down.circle.fill", tint="blue", progress=0)
for done in range(1, 101):
    send(type="update", id="file-1", progress=done / 100, status=f"{done}%")
send(type="end", id="file-1")
```

### 你发给岛民的

| `type` | 作用 | 字段 |
| --- | --- | --- |
| `hello` | 报上名字（可以不发）。岛民回一条 `ready` | `app`：活动归在谁名下，一般是 bundle id；`name`：显示在设置里的名字 |
| `show` | 显示一个活动。同一个 `id` 再 `show` 是整个替换 | `id` 加[活动字段](#活动字段) |
| `update` | 只改给了的字段 | `id` 加要改的字段；字段给 `null` 是清掉 |
| `end` | 结束活动 | `id`；`after`：过几秒才拿掉。可以带上活动字段，作为结束前最后的样子 |
| `notify` | 弹一条通知，过几秒自己消失 | 活动字段；`duration` 默认 4 秒，最长 15 秒。回复里带着它的 `id` |
| `effect` | 只放一次特效 | `name`：`pulse`、`shake` 或 `confetti` |
| `list` | 列出自己名下的活动 | |
| `subscribe` | 以后自己名下所有活动的事件都发到这条连接 | |
| `ping` | 什么也不做 | |

不发 `hello` 的话，岛民按连过来的进程认：进程在某个 `.app` 里就用它的 bundle id 和名字，否则用可执行文件的名字。

任何消息都可以带一个 `seq`（数字或字符串）。带了的，岛民处理完回一条 `{"type":"ok","re":<seq>}`，
或者 `{"type":"error","re":<seq>,"message":"…"}`；没带的，成功了不回，出错了照样回一条 `error`。

### 活动字段

内容：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `title` | 字符串 | 标题，最多 80 个字 |
| `subtitle` | 字符串 | 标题下面的一行小字，最多 160 个字 |
| `status` | 字符串 | 很短的状态（`"12 MB/s"`、`"3/5"`），最多 16 个字。显示在卡片右侧 |
| `symbol` | 字符串 | [SF Symbol](https://developer.apple.com/sf-symbols/) 的名字 |
| `emoji` | 字符串 | 用一个 emoji 当图标 |
| `image` | 字符串 | 图片：文件路径、`file://` 地址，或者 `data:…;base64,…`。会缩到 128 像素以内 |
| `appIcon` | 字符串 | 用某个 App 的图标（bundle id）。四种图标都没给时，用你自己这个 App 的图标 |
| `tint` | 字符串 | 主题色：`#RRGGBB`，或者 `red` `orange` `yellow` `green` `mint` `teal` `cyan` `blue` `indigo` `purple` `pink` `white` `gray` |
| `progress` | 0…1 | 进度。收起时是右侧的进度环，卡片上是进度条 |
| `indeterminate` | 布尔 | 不知道进度：转圈 |
| `timer` | 对象 | `{"end": 时间戳}` 倒计时到这个时刻；`{"in": 秒}` 从现在起倒计时；`{"start": 时间戳}` 从这个时刻起正计时。时间戳是 Unix 秒。计时由岛民自己走，不用你每秒更新 |
| `countdown` / `stopwatch` | 秒 / `true` | `timer` 的简写：倒计时这么多秒 / 从现在起正计时 |
| `actions` | 数组 | 卡片上的按钮，最多 3 个：`{"id", "title", "symbol", "url", "style"}`，`style` 是 `normal`、`prominent` 或 `destructive` |
| `url` | 字符串 | 点卡片时打开 |

外观和行为：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `leading` / `trailing` | 字符串 | 收起时左、右两侧放什么：`auto` `icon` `progress` `spinner` `bars`（跳动的音量条）`dot`（呼吸的圆点）`timer` `status` `none`。默认左边图标，右边按有什么放什么（转圈 › 进度环 › 计时 › 状态文字） |
| `effect` | 字符串 | 整座岛的特效。持续的：`glow`（一圈呼吸的光）`border`（边上有一段光来回走）`rainbow`（转动的彩虹边）`shimmer`（扫过的高光）；一次性的：`pulse`（鼓一下）`shake`（晃一晃）`confetti`（彩带）。给 `null` 关掉 |
| `banner` | 布尔 / 秒 | 让岛自己展开亮一下（默认 3.5 秒，最长 15 秒）。重要的变化才用 |
| `priority` | -1、0、1 | 谁排在前面。同一级里后来的在前 |
| `duration` | 秒 | 过这么久自己结束 |
| `detached` | 布尔 | 连接断了也留着。默认是跟着连接走：你的进程退出，活动就消失 |
| `ttl` | 秒 | 留着的活动超过这么久没更新就算过期，默认 600，最长一天 |

点了才会打开的 `url`：网址和其他 App 的链接照常打开；本机的文件不会直接打开，只在访达里选中它（文件夹可以直接打开）。

### 岛民发给你的

| `type` | 什么时候 | 字段 |
| --- | --- | --- |
| `ready` | 回你的 `hello` | `version`（协议版本，现在是 1）、`app`、`islander`（岛民的版本） |
| `ok` / `error` | 回带 `seq` 的消息；出错时没带 `seq` 的也回 | `re`、`message` |
| `action` | 用户点了卡片上的按钮 | `id`、`action`（按钮的 id） |
| `tap` | 用户点了卡片 | `id` |
| `dismissed` | 活动没了，而且不是你自己 `end` 的 | `id`、`reason`：`user`（用户关掉）、`expired`（`duration` 到了）、`stale`（留着的活动过期）、`muted`（用户在设置里关掉了你，或者关掉了实时活动） |
| `timer` | 倒计时到点了。岛会弹出来提醒；没设 `duration` 的话 8 秒后自己结束（那时你会收到 `dismissed`，原因是 `expired`） | `id` |

事件发给放这个活动的那条连接，以及 `subscribe` 过的连接。

### 限制

| | |
| --- | --- |
| 每个 App 同时的活动 | 8 个 |
| 岛上总共 | 24 个，展开时显示前 4 张卡片 |
| 一行 | 256 KB（超过会被断开） |
| 同时的连接 | 32 条 |
| 每条连接 | 每秒 400 条消息；所有连接加起来每秒 1200 条。超过的不丢，岛民先不读你这条连接（你会感觉到写变慢了） |

## 性能

岛是一直挂在屏幕上的东西，所以这套接口是照着「挂一整天也不该被察觉」来做的：

- **会动的东西都是图层动画。** 进度环、转圈、音量条、特效都交给系统的渲染服务去画，岛民自己的进程不用一帧一帧地算。
  每个持续的动画都限了帧率（30 帧，只是明暗变化的 20 帧）：不限的话，系统会按屏幕的刷新率（120 / 144 Hz）陪着合成。
- **进度更新不经过界面重算。** 最勤的更新是进度：岛收着的时候，它只动进度环那一个图层。
- **更新可以随便发。** 解析在后台线程；同一个活动连着来的更新会合并，界面每秒最多刷新 30 次；每条连接每秒最多处理 400 条。
- **不轮询。** 计时由系统的文字计时器走；过期、收回横幅只在最近的那个时刻醒一次。
- **持续的特效播 24 秒就安静下来**（发光停在一圈静止的光上）。低电量模式下，或者系统开着「减弱动态效果」时，特效全部停用。

实测（Release 构建）：

| 情况 | 岛民进程的 CPU |
| --- | --- |
| 挂着一个静止的活动，或者一直在动的指示器、特效 | 量不出来（和没有活动时一样） |
| 每秒 5 次进度更新 | 不到 1% |
| 每秒 20 次进度更新 | 约 1% |
| 一条连接全力发更新（每秒几千条） | 约 3% 封顶 |

以上是在 MacBook Pro（M 系列）上，占一个核的百分比。动画交给了系统，所以还要看窗口服务（WindowServer）多做了多少事。
在一台 144 Hz 屏幕的 Mac mini 上：转圈、音量条让它多用 2～3 个百分点，各种特效 0～2 个百分点。
（不限帧率的话，同样一个转圈是 44 个百分点。）

## 用户那边能管什么

「设置 › 实时活动」：

- 整个关掉实时活动，或者只关掉特效。
- 关掉「允许其他 App 往岛上放内容」：套接字就不开了。
- 接进来过的 App 会列出来，可以单独关掉某一个（它会收到 `muted`，之后的消息都回 `error`）。

## 安全上的说明

- 套接字的权限是 `0600`，放在 `0700` 的目录里：只有当前用户的进程能连。
- App 的名字是对方自己报的，同一个用户下的进程想冒充别的名字是做得到的。设置里按 App 的开关是给「我不想看到它的内容」用的，不是安全边界。
- 岛民只画固定的几种版式，不执行别人的代码，也不加载网页。
- 图片由岛民读取：路径在桌面、文稿这类受保护的文件夹里时，系统可能会问用户要不要允许岛民访问。想避开就用 `data:` 地址。
- 沙盒里的 App（比如 Mac App Store 上架的）默认连不上：系统不让它往自己容器外面的套接字发起连接。
  只给这个路径的文件访问例外权利也不行，加上网络权利还是不行（在 macOS 27.3 上实测）。
  能连上的做法是加一条沙盒规则例外，放行往这个套接字的连接：

  ```xml
  <key>com.apple.security.temporary-exception.sbpl</key>
  <array>
      <string>(allow network-outbound (regex #"/Library/Application Support/Islander/islander\.sock$"))</string>
  </array>
  ```

  这是临时例外权利。带着它上架 Mac App Store 能不能过审，没有试过。
