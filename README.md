<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Islander icon">
</p>

<h1 align="center">Islander 岛民</h1>

<p align="center">
  Tuck menu bar icons into the notch. Point at the notch and they drop down in a Dynamic Island.
</p>

<p align="center">
  <b>English</b> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/kadaliao/islander/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/kadaliao/islander"></a>
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-blue">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/github/license/kadaliao/islander"></a>
</p>

<p align="center">
  <img src="docs/images/demo.gif" width="880" alt="Point at the notch and the island drops down with your hidden icons; click one to open its menu">
</p>

---

A notched MacBook has little room for menu bar icons, and the ones that don't fit
silently disappear behind the notch. Islander hides the icons you rarely need and
shows them in an island that grows out of the notch when you point at it. Click
an icon there and its menu opens right below it.

The interface is in Simplified Chinese.

## Highlights

- **Hidden icons live in the notch.** Move the pointer onto the notch and the
  island drops down with your hidden icons; click one to open its menu in place.
- **Arrange everything in Settings.** *Menu Bar Layout* shows your real icons in
  three rows: kept in the menu bar, hidden on the island, and always hidden. Drag
  icons between rows, or right-click / double-click one. Islander moves the real
  menu bar icons for you, including ones that are off-screen or behind the notch.
- **Always hidden.** Icons you never want to see stay out of both the menu bar
  and the island. Hold ⌥ while pointing at the notch to see them anyway.
- **Matches your menu bar.** A black island on a dark menu bar, frosted glass on
  a light one, or pick one in Settings.
- **Optional Dock icon.** Click it to open Settings; right-click it to open the
  island or the menu bar layout.
- **Live activities.** The island also works as a real Dynamic Island: a
  download's progress, a timer or a build result sits beside the notch and pops
  out when it needs your attention, with effects such as a glow, a running
  light and confetti. Other apps and scripts can put their own there, see below.

## Live activities

Islander comes with a few of its own:

- **Downloads.** Files that Safari, Chrome and other browsers download to your
  Downloads folder. When one finishes the island says so, and a click shows
  the file in Finder.
- **Headphones and speakers.** The name of a Bluetooth headset or speaker when
  it connects.
- **Now playing.** The song Music or Spotify is playing, with pause and next.
- **Power.** The battery level when you plug in.
- **Microphone and camera in use** (off by default). Which app is using the
  microphone, and for how long.
- **Upcoming events** (off by default, needs access to your calendar). A
  countdown from 10 minutes before an event starts, and a Join button when the
  event has a meeting link.

All of them wait for the system to report a change. None of them polls. Each
has its own switch in Settings › 实时活动.

Other apps, scripts and the command line can put things on the island too.
Islander's own executable is the command line when you give it a command:

```sh
sudo ln -sf /Applications/Islander.app/Contents/MacOS/Islander /usr/local/bin/islander

islander notify "Build succeeded" "42 seconds" --symbol checkmark.circle.fill --tint green --effect confetti
islander run -- make build        # a stopwatch while it runs, then success or failure
islander timer 5m "Noodles"       # a countdown; the island pops out at zero
islander show --id dl --title "Xcode.xip" --symbol arrow.down.circle.fill --progress 0.4
```

Mac apps can use `IslanderKit`, the Swift library in this repository. Any other
language writes JSON to a local socket, one object per line. Apps send data
only and Islander does the drawing. The animations run in the system's render
server at a capped frame rate. The [API documentation](docs/API.md) has the
details and the measured cost. Settings › 实时活动 turns it all off, or one app
at a time.

## Install

Download `Islander-<version>.dmg` from
[Releases](https://github.com/kadaliao/islander/releases/latest), open it, and
drag Islander into Applications. It is signed with a Developer ID and notarized.
Or install it with Homebrew:

```sh
brew install --cask kadaliao/tap/islander
```

Islander requires macOS 14 or later and is developed and tested on macOS 26.
On a Mac without a notch it draws a virtual notch in the middle of the menu bar.
Additional displays show nothing until you point at the top center of the screen;
the island then opens there. You can turn this off in Settings › Dynamic Island.

Islander checks GitHub for a new version about once a day, downloads it in the
background, and installs it while you're away from the Mac. You can turn this
off in Settings › General.

### Permissions

- **Accessibility**: to tell which app each menu bar icon belongs to, open
  their menus, and move icons when you rearrange them.
- **Screen Recording**: to capture what the icons look like. Without it the
  island shows each app's icon instead. Islander only reads the menu bar.

## Build from source

Requires Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make run       # build a Debug copy and launch it
make icon      # regenerate the app icon (Islander/App/AppIcon.icon)
make release   # signed, notarized DMG and zip in build/release (maintainers)
```

## License

[MIT](LICENSE)
