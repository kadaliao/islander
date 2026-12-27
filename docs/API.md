# Putting things on the island: the live activity API

**English** · [简体中文](API.zh-CN.md)

Islander's island is not only for menu bar icons. Other apps, scripts and the
command line can put *live activities* on it: a download's progress, a timer, a
recording indicator, a build result. The island normally hides in the notch.
While an activity is on it, a small ear grows on each side of the notch. When
something needs attention the island pops out on its own, and when you point at
it, it opens into cards.

There are three ways in. They can all do the same things:

| | Good for |
| --- | --- |
| [Command line](#command-line) | scripts, terminals, CI, Shortcuts |
| [IslanderKit, a Swift library](#swift-library) | Mac apps |
| [The protocol](#protocol) | any other language: one socket, one JSON object per line |

Apps that connect send **data only** (a title, a progress value, an icon).
Islander does the drawing. So the island looks the same whoever is on it, and
what it costs is predictable (see [Performance](#performance)).

Islander's interface is in Simplified Chinese, so the command line's help and
messages are too. The API needs Islander 0.3.0 or later.

## Three shapes

- **Compact**: an ear on each side of the notch, an icon on the left and a
  status on the right (a progress ring, a timer or a few characters). With
  several activities it shows the one at the front.
- **Banner**: the island opens by itself to show one card and closes again
  after a few seconds. Used by notifications and by a countdown that reaches
  zero.
- **Expanded**: point at the island and every activity is a card (up to four
  are shown) above your hidden menu bar icons. A card can have a progress bar
  and buttons, can be clicked, and can be closed.

On a Mac without a notch, the virtual island in the middle of the menu bar
behaves the same way. The island on an additional display draws nothing until
you point at it, so there activities only appear in the expanded island.

## Command line

Islander's own executable is the command line when you give it a command, so
there is nothing else to install. A short name helps:

```sh
sudo ln -sf /Applications/Islander.app/Contents/MacOS/Islander /usr/local/bin/islander
```

`/usr/local/bin` belongs to the system, hence `sudo`. If the directory doesn't
exist, run `sudo mkdir -p /usr/local/bin` first. Any other directory in your
`PATH` works too.

```sh
# an activity with progress
islander show --id build --title "Building" --symbol hammer.fill --tint orange --progress 0.2
islander update --id build --progress 0.6 --status "3/5"
islander end --id build

# a notification that goes away after a few seconds
islander notify "Build succeeded" "42 seconds" --symbol checkmark.circle.fill --tint green --effect confetti

# wrap a command: a stopwatch while it runs, then success or failure; its exit status is passed through
islander run -- make build
islander run --title "Tests" -- npm test

# a countdown; the island pops out when it reaches zero
islander timer 5m "Noodles"

# an activity with buttons; --wait stays connected and prints what the user clicks
islander show --id rec --title "Recording" --symbol mic.fill --tint red \
  --leading bars --stopwatch --action stop=Stop --action pause=Pause --wait
# {"action":"pause","id":"rec","type":"action"}

# stay connected and print every event for your activities, one JSON object per line
islander listen
```

`islander help` lists every command and option. A few notes:

- The command exits as soon as it has sent its message, so the activities it
  shows are **detached** by default: they stay, and expire after 10 minutes
  without an update (`--ttl` changes that). `show --wait` and `run` stay
  connected instead, and the activity goes away when you press Ctrl-C.
- `--app NAME` sets who the activity belongs to (`cli` by default). Each name
  has its own activities and its own switch in Settings.
- Durations can be written `90`, `45s`, `5m`, `1h30m` or `2:30`.
- Exit status: `0` success, `64` usage error, `69` Islander is not running (or
  the API is turned off), `1` anything else. `run` returns the wrapped
  command's own status, and runs the command even when Islander is not running.

## Swift library

The repository is a Swift package. The library is `IslanderKit` (macOS 12 or
later, no dependencies):

```swift
// Package.swift
dependencies: [.package(url: "https://github.com/kadaliao/islander", from: "0.3.0")],
targets: [.target(name: "MyApp", dependencies: [.product(name: "IslanderKit", package: "islander")])]
```

```swift
import IslanderKit

let island = IslanderClient(app: Bundle.main.bundleIdentifier, name: "My App")

// show
var export = IslanderActivity(title: "Exporting", subtitle: "Deck.key",
                              symbol: "square.and.arrow.up.fill", tint: "teal", progress: 0)
export.actions = [.init(id: "cancel", title: "Cancel", style: .destructive)]
island.show(id: "export", export)

// update: only the fields that changed. Send as often as you like, there is no need to throttle
island.update(id: "export", IslanderActivity(status: "3/12", progress: 0.25))

// what the user did on the island
island.onEvent { event in
    if event.kind == .action, event.action == "cancel" { cancelExport() }
}

// end, then a notification
island.end(id: "export")
island.notify(IslanderActivity(title: "Export finished", symbol: "checkmark.circle.fill", tint: "green", effect: .confetti))
```

- Every method returns immediately and can be called from any thread. Events
  arrive on the library's own background queue.
- Nothing happens while Islander is not running. The library remembers your
  activities and shows them again when Islander starts or restarts.
- When your app quits or crashes the connection closes, and activities that
  are not `detached` leave the island with it.
- To send just a message or two, `IslanderConnection` is the lower-level
  blocking interface (the command line is written with it).

## Protocol

Islander listens on a Unix domain socket:

```
~/Library/Application Support/Islander/islander.sock
```

One message per line: a JSON object, UTF-8, ending in `\n`. You can send as
soon as you are connected. There is no handshake.

```sh
echo '{"type":"notify","title":"Hello","symbol":"hand.wave.fill"}' \
  | nc -U "$HOME/Library/Application Support/Islander/islander.sock"
```

```python
import json, os, socket

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(os.path.expanduser("~/Library/Application Support/Islander/islander.sock"))
def send(**message):
    s.sendall((json.dumps(message) + "\n").encode())

send(type="hello", app="com.example.downloader", name="Downloader")
send(type="show", id="file-1", title="Xcode.xip", symbol="arrow.down.circle.fill", tint="blue", progress=0)
for done in range(1, 101):
    send(type="update", id="file-1", progress=done / 100, status=f"{done}%")
send(type="end", id="file-1")
```

### What you send

| `type` | What it does | Fields |
| --- | --- | --- |
| `hello` | Says who you are (optional). Islander answers `ready` | `app`: who the activities belong to, usually a bundle id; `name`: the name shown in Settings |
| `show` | Shows an activity. A second `show` with the same `id` replaces it | `id` and the [activity fields](#activity-fields) |
| `update` | Changes only the fields you give | `id` and the fields to change; `null` clears a field |
| `end` | Ends an activity | `id`; `after`: remove it this many seconds later. Activity fields are accepted as its final state |
| `notify` | A notification that goes away by itself | activity fields; `duration` is 4 seconds by default and at most 15. The reply carries its `id` |
| `effect` | Plays an effect once | `name`: `pulse`, `shake` or `confetti` |
| `list` | Lists your activities | |
| `subscribe` | From now on, send this connection the events of all your activities | |
| `ping` | Does nothing | |

Without a `hello`, Islander names you after the connecting process: the bundle
id and name of the `.app` it runs from, or else the name of its executable.

Any message may carry a `seq` (a number or a string). If it does, Islander
answers `{"type":"ok","re":<seq>}` or
`{"type":"error","re":<seq>,"message":"…"}` once it has handled it. Without a
`seq` there is no answer on success, and still an `error` on failure.

### Activity fields

Content:

| Field | Type | |
| --- | --- | --- |
| `title` | string | Up to 80 characters |
| `subtitle` | string | A smaller line under the title, up to 160 characters |
| `status` | string | A very short status (`"12 MB/s"`, `"3/5"`), up to 16 characters, at the right of the card |
| `symbol` | string | The name of an [SF Symbol](https://developer.apple.com/sf-symbols/) |
| `emoji` | string | One emoji as the icon |
| `image` | string | An image: a file path, a `file://` URL or a `data:…;base64,…` URL. It is scaled down to 128 pixels |
| `appIcon` | string | The icon of an app (bundle id). With none of the four, your own app's icon is used |
| `tint` | string | `#RRGGBB`, or `red` `orange` `yellow` `green` `mint` `teal` `cyan` `blue` `indigo` `purple` `pink` `white` `gray` |
| `progress` | 0…1 | A ring at the right when compact, a bar on the card |
| `indeterminate` | boolean | Progress is unknown: a spinner |
| `timer` | object | `{"end": timestamp}` counts down to that moment, `{"in": seconds}` counts down from now, `{"start": timestamp}` counts up from that moment. Timestamps are Unix seconds. Islander runs the clock, you do not send an update every second |
| `countdown` / `stopwatch` | seconds / `true` | Short for `timer`: count down this many seconds / count up from now |
| `actions` | array | Up to three buttons on the card: `{"id", "title", "symbol", "url", "style"}`, where `style` is `normal`, `prominent` or `destructive` |
| `url` | string | Opened when the card is clicked |

Appearance and behavior:

| Field | Type | |
| --- | --- | --- |
| `leading` / `trailing` | string | What the left and right ears show: `auto` `icon` `progress` `spinner` `bars` (bouncing level bars) `dot` (a breathing dot) `timer` `status` `none`. By default the icon is on the left, and the right shows whichever of these you gave: spinner, progress ring, timer, status text |
| `effect` | string | An effect on the whole island. Lasting: `glow` (a breathing halo), `border` (a light running along the edge), `rainbow` (a turning rainbow edge), `shimmer` (a highlight sweeping across). One-shot: `pulse`, `shake`, `confetti`. `null` turns it off |
| `banner` | boolean / seconds | Opens the island by itself for a moment (3.5 seconds by default, at most 15). Use it for changes that matter |
| `priority` | -1, 0, 1 | Who is in front. Within a level, the newest |
| `duration` | seconds | Ends by itself after this long |
| `detached` | boolean | Stays when the connection closes. By default an activity lives as long as its connection: when your process exits, it goes |
| `ttl` | seconds | A detached activity expires after this long without an update. 600 by default, at most a day |

A `url` is only opened by a click. Web addresses and other apps' URLs open as
usual. A local file is not opened: Islander shows it in Finder instead (a
folder is opened).

### What Islander sends

| `type` | When | Fields |
| --- | --- | --- |
| `ready` | In answer to `hello` | `version` (of the protocol, now 1), `app`, `islander` (Islander's version) |
| `ok` / `error` | In answer to a message with a `seq`; errors also without one | `re`, `message` |
| `action` | The user clicked a button on the card | `id`, `action` (the button's id) |
| `tap` | The user clicked the card | `id` |
| `dismissed` | The activity is gone and you did not `end` it | `id`, `reason`: `user` (closed by the user), `expired` (its `duration` ran out), `stale` (a detached activity expired), `muted` (the user turned you off in Settings, or turned live activities off) |
| `timer` | A countdown reached zero. The island pops out, and without a `duration` the activity ends 8 seconds later (you then get `dismissed` with `expired`) | `id` |

Events go to the connection that showed the activity and to connections that
sent `subscribe`.

### Limits

| | |
| --- | --- |
| Activities per app | 8 |
| Activities on the island | 24; the first 4 are shown as cards |
| One line | 256 KB (longer closes the connection) |
| Connections | 32 |
| Per connection | 400 messages a second, and 1200 a second over all connections. Nothing is dropped: Islander stops reading your connection for a moment (your writes slow down) |

## Performance

The island is on screen all day, so the API is built to go unnoticed all day:

- **Everything that moves is a layer animation.** Rings, spinners, level bars
  and effects are drawn by the system's render server, and Islander's own
  process does not compute frames. Every continuous animation has a frame rate
  (30 frames a second, 20 where only brightness changes). Without one, the
  system composites at the display's refresh rate (120 or 144 Hz).
- **A progress update does not rebuild the interface.** Progress is the most
  frequent update. While the island is closed it changes one layer, the ring.
- **Send updates as often as you like.** Parsing happens on a background
  thread, consecutive updates to one activity are merged, the interface is
  refreshed at most 30 times a second, and a connection is read at 400 messages
  a second at most.
- **No polling.** Timers are drawn by the system's timer text. Expiry and
  closing a banner wake Islander once, at the next deadline.
- **A lasting effect plays for 24 seconds and then rests** (the glow stays as a
  still halo). In Low Power Mode, or with Reduce Motion on, effects are off.

Measured with a Release build:

| | CPU of Islander's process |
| --- | --- |
| A still activity, or indicators and effects that keep moving | not measurable (the same as with no activity) |
| 5 progress updates a second | under 1% |
| 20 progress updates a second | about 1% |
| One connection sending as fast as it can (thousands a second) | about 3%, and no more |

That is on a MacBook Pro with Apple silicon, as a share of one core. Because
the animations are handed to the system, what matters as well is how much more
the window server does. On a Mac mini with a 144 Hz display, a spinner or level
bars cost it 2 to 3 percentage points more, and the effects 0 to 2. (Without a
frame rate, that same spinner costs 44.)

## What the user controls

In Settings › 实时活动 (Live Activities):

- Turn live activities off, or only the effects.
- Turn off "allow other apps to put content on the island": the socket is
  closed.
- Every app that has connected is listed and can be turned off by itself (it
  gets `muted`, and its later messages get an `error`).

## Security notes

- The socket has mode `0600` and sits in a `0700` directory: only processes of
  the same user can connect.
- An app's name is whatever it says it is, and a process of the same user can
  claim another name. The per-app switch in Settings is for "I don't want to
  see this app's content". It is not a security boundary.
- Islander draws a fixed set of layouts. It does not run anyone's code or load
  web content.
- Islander reads the images. For a path inside a protected folder such as
  Desktop or Documents, macOS may ask the user whether Islander may access it.
  A `data:` URL avoids that.
- A sandboxed app (one from the Mac App Store, for example) cannot connect by
  default: the sandbox denies outgoing connections to a socket outside the
  app's container. A file access exception for the path is not enough, with or
  without the network entitlement (tested on macOS 27.3). What works is a
  sandbox rule exception that allows connections to this socket:

  ```xml
  <key>com.apple.security.temporary-exception.sbpl</key>
  <array>
      <string>(allow network-outbound (regex #"/Library/Application Support/Islander/islander\.sock$"))</string>
  </array>
  ```

  It is a temporary exception entitlement. Whether App Review accepts it has
  not been tried.
