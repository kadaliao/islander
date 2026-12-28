<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="岛民图标">
</p>

<h1 align="center">岛民 Islander</h1>

<p align="center">
  把菜单栏图标藏进刘海，鼠标移到刘海上，它们就出现在灵动岛里。
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b>
</p>

<p align="center">
  <a href="https://github.com/kadaliao/islander/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/kadaliao/islander"></a>
  <img alt="macOS 14 或更新" src="https://img.shields.io/badge/macOS-14%2B-blue">
  <a href="LICENSE"><img alt="许可证" src="https://img.shields.io/github/license/kadaliao/islander"></a>
</p>

<p align="center">
  <img src="docs/images/demo.gif" width="880" alt="鼠标移到刘海上，岛带着藏起来的图标展开；点一下图标，菜单就在它下方打开">
</p>

---

带刘海的 MacBook 菜单栏放不下几个图标，放不下的会悄悄躲到刘海后面。岛民把不常用的图标藏起来，
鼠标移到刘海上时，从刘海里长出一座岛来显示它们；点一下，菜单就在它正下方弹出来。

## 功能

- **藏起来的图标住在刘海里。** 鼠标移到刘海上，岛就带着藏起来的图标展开；点一下图标，菜单就地打开。
- **在设置里整理一切。** 「菜单栏布局」用你菜单栏上的真实图标排成三排：留在菜单栏、藏到岛上、永远隐藏。
  在三排之间拖动图标，或者右键 / 双击它。岛民会替你移动菜单栏上真实的图标，屏幕外、刘海后面的也行。
- **永远隐藏。** 不想看到的图标既不占菜单栏，也不出现在岛上。按住 ⌥ 再把鼠标移到刘海上，才会显示它们。
- **跟菜单栏一个颜色。** 深色菜单栏上是黑色的岛，浅色菜单栏上是毛玻璃；也可以在设置里固定一种。
- **可选的 Dock 图标。** 点它打开设置；右键可以展开灵动岛、调整菜单栏布局。
- **实时活动。** 岛也可以当真正的灵动岛用：下载进度、计时、构建结果挂在刘海两侧，需要提醒时自己弹出来，
  还带发光、流光、彩带这些特效。别的 App 和脚本都能接进来，见下面。

## 实时活动

岛民自己带着几种，装上就有：

- **下载进度。** Safari、Chrome 这些浏览器下到「下载」文件夹的文件；下完时提示，点一下在访达里找到它。
- **耳机、音箱连上。** 蓝牙耳机、蓝牙音箱连上时报一下名字。
- **正在播放。** Music 和 Spotify 正在放的歌，可以在岛上暂停、切歌。
- **接上电源。** 报一下电量。
- **麦克风、摄像头使用中**（默认关）。哪个 App 在用麦克风，用了多久。
- **日程开始前提醒**（默认关，要允许岛民读取日历）。开始前 10 分钟挂上倒计时，到点提醒；
  日程里有会议链接的，卡片上带「加入」。

它们都是等系统来通知，不轮询。每一种在「设置 › 实时活动」里有自己的开关。

别的 App、脚本、命令行也都可以往岛上放东西。岛民自己的可执行文件带上命令就是命令行：

```sh
sudo ln -sf /Applications/Islander.app/Contents/MacOS/Islander /usr/local/bin/islander

islander notify "构建成功" "用时 42 秒" --symbol checkmark.circle.fill --tint green --effect confetti
islander run -- make build        # 跑的时候岛上挂着计时，跑完弹出成功或失败
islander timer 5m "泡面"           # 倒计时，到点时岛自己弹出来
islander show --id dl --title "下载 Xcode.xip" --symbol arrow.down.circle.fill --progress 0.4
```

Mac App 可以用仓库里的 Swift 库 `IslanderKit`；其他语言直接往一个本机套接字写 JSON，一行一条。
接进来的 App 只给数据，画由岛民来画；动画都交给系统的渲染服务并限了帧率，实测的开销写在文档里。
完整说明见[接口文档](docs/API.zh-CN.md)。在「设置 › 实时活动」里可以整个关掉，或者单独关掉某个 App。

## 安装

从 [Releases](https://github.com/kadaliao/islander/releases/latest) 下载 `Islander-<版本>.dmg`，
打开后把岛民拖进「应用程序」。已用 Developer ID 签名并公证。也可以用 Homebrew 安装：

```sh
brew install --cask kadaliao/tap/islander
```

需要 macOS 14 或更新，在 macOS 26 上开发和测试。没有刘海的 Mac 上，岛民会在菜单栏正中间画一个虚拟刘海。
其余的外接显示器上平时什么都不显示，鼠标移到屏幕顶部正中间时，岛就在那里展开。可以在「设置 › 灵动岛」里关掉。

岛民大约每天去 GitHub 检查一次新版本，在后台下载，等你离开电脑时自己装上。可以在「设置 › 通用」里关掉。

### 权限

- **辅助功能**：识别菜单栏上每个图标属于哪个 App，替你点开它们的菜单，以及在调整布局时移动图标。
- **屏幕录制**：截取图标的样子。没有这项权限时，岛上显示对应 App 的图标。岛民只读取菜单栏。

## 从源码构建

需要 Xcode 26 或更新，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```sh
make run       # 构建调试版并启动
make icon      # 重新生成 App 图标（Islander/App/AppIcon.icon）
make release   # 签名、公证后的 DMG 和 zip，放在 build/release（维护者用）
```

## 许可证

[MIT](LICENSE)
