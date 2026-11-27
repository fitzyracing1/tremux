<p align="center"><img src="docs/icon.png" width="120" alt="Tremux icon"></p>

# Tremux

**A Termux-style terminal for iPhone and iPad, distributed through GitHub for sideloading.**

[![CI](https://github.com/fitzyracing1/tremux/actions/workflows/ci.yml/badge.svg)](https://github.com/fitzyracing1/tremux/actions/workflows/ci.yml)

Tremux gives you a real terminal on iOS: a full VT100/xterm emulator with colors and
scrollback, a Termux-style extra-keys row (Esc, Ctrl, Tab, arrows, `-`, `/`, `|` …),
and a shell with the everyday file commands, all working inside the app's sandbox.

> Tremux is inspired by [Termux](https://termux.dev) for Android. It is an independent
> project, not affiliated with or endorsed by Termux, and shares no code or artwork with it.

## Status: v0.2

| Works today | |
|---|---|
| Terminal | [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) emulator, ANSI colors, 10,000-line scrollback, links, copy |
| Keyboard | system keyboard plus two-row extra keys: `ESC / - \| HOME ↑ END PGUP` and `TAB CTRL ~ > ← ↓ → PGDN` |
| Line editing | ←/→ cursor, ↑/↓ history, Tab completion (commands and paths), Ctrl-A/E/U/K/W/C/L |
| Commands | `ls cd pwd cat echo mkdir rm cp mv touch clear help` plus `env export unset history whoami uname date exit pkg` |
| Shell syntax | quotes, `$VAR`/`${VAR}`/`$?`, `~`, `*`/`?` globs, pipes `\|`, redirects `> >> <`, `;` `&&` `\|\|`, `# comments` |
| Files | home (`~`) is the app's Documents folder, which also shows up in the iOS **Files** app |
| Remote mode | `remote on` lets a paired computer run commands in Tremux through a relay (see below) |

## Remote mode

Drive Tremux from your computer. On the phone:

```
remote on
```

Tremux shows a pairing code such as `K7QD-M2XP` and a red **REMOTE CONTROL ON** banner.
On the computer (needs the relay token, see [relay/README.md](relay/README.md)):

```sh
node relay/tremux-remote.js K7QD-M2XP "ls -la"    # one command: prints output, exits with its status
node relay/tremux-remote.js K7QD-M2XP             # interactive
```

Each command runs in Tremux exactly as if typed and is echoed on screen as
`[remote] ~ $ ls -la`. `remote off` (or **Stop** in the banner) ends it; `remote status`
shows the state. Keep Tremux in the foreground while remote is on (iOS suspends
background network connections); the screen stays awake while it is on.
Use `remote on --relay wss://host` or `export TREMUX_RELAY=wss://host` for your own relay.

## Why GitHub only (no App Store)

App Store review guideline 2.5.2 does not allow apps to download or run code that changes
what the app does, which rules out a package manager, a Linux userland or anything that
behaves like Termux. Distributing the `.ipa` on GitHub and sideloading it lets Tremux grow
into a real developer environment without having to strip it down for review. Every
release is built in the open by GitHub Actions from the tagged commit.

## Install (sideload)

Download `Tremux.ipa` from the [Releases page](https://github.com/fitzyracing1/tremux/releases).
The `.ipa` is **unsigned**; your sideloading tool signs it for your device.

- **AltStore / SideStore** (any iPhone, free Apple ID): open AltStore/SideStore → *My Apps*
  → **+** → pick `Tremux.ipa`. With a free Apple ID the app has to be refreshed every 7 days
  (AltStore/SideStore can do this automatically).
- **Sideloadly** (Windows/macOS): drag `Tremux.ipa` in, sign in with your Apple ID, *Start*.
- **TrollStore** (supported iOS versions only): share the `.ipa` to TrollStore and tap
  *Install*. TrollStore apps are not subject to the 7-day expiry.
- **Xcode** (developers): build from source, see below.

Requires iOS 16 or newer. iPhone and iPad are supported.

## Build from source

You need a Mac with Xcode 16 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/fitzyracing1/tremux && cd tremux
swift test                 # run the shell/command unit tests
brew install xcodegen
xcodegen generate          # creates Tremux.xcodeproj from project.yml
open Tremux.xcodeproj      # pick your team under Signing, then Run on your device
```

Build an unsigned `.ipa` the same way CI does:

```sh
xcodebuild -project Tremux.xcodeproj -scheme Tremux -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath DerivedData \
  -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO build
mkdir Payload && cp -R DerivedData/Build/Products/Release-iphoneos/Tremux.app Payload/
zip -qry Tremux.ipa Payload
```

## Architecture

Stock iOS (no jailbreak) puts hard limits on a terminal app:

- **No `fork()`/`posix_spawn()`** of arbitrary programs: an app is a single process.
- **No executing downloaded native code**: every executable page must be signed, so you
  cannot unpack a Linux or Darwin binary and run it.
- **No JIT** for sideloaded apps (outside of debugger tricks), so fast binary
  translation is unavailable too.

That rules out the Termux approach (a real Linux userland running as child processes),
so Tremux is built in two layers:

```
┌──────────────────────── Tremux.app (SwiftUI) ────────────────────────┐
│  SwiftTerm TerminalView  ◀── feed ──  TerminalSession  ──▶ ExtraKeys │
│        │ keystrokes                        ▲                         │
│        ▼                                   │ output                  │
│  ┌─────────────────────── TremuxCore (Swift package) ──────────────┐ │
│  │ LineEditor → ShellParser → Shell → CommandRegistry → commands   │ │
│  │ (readline)   (quotes,$VAR,  (pipes,   (plug-in point:            │ │
│  │               |, >, &&)     redirects) ShellCommand/Package)     │ │
│  └──────────────────────────────────────────────────────────────────┘ │
│                         App sandbox: Documents = ~                   │
└──────────────────────────────────────────────────────────────────────┘
```

1. **Terminal**: SwiftTerm renders a real xterm-compatible screen, so anything we add
   later (an interpreter, ssh, a full-screen editor) can use escape sequences, colors and
   the alternate screen.
2. **In-process shell (`TremuxCore`)**: since there is no pty and no child process,
   Tremux does its own line discipline (`LineEditor`), parsing (`ShellParser`) and
   execution (`Shell`). Commands are Swift types that conform to `ShellCommand` and run
   inside the app, the same approach as [ios_system](https://github.com/holzschu/ios_system)
   / a-Shell. Pipes and redirects pass text between commands in memory.
   `TremuxCore` has no UIKit dependency, so it is unit-tested with plain `swift test`.

### Adding a command (the plug-in point)

```swift
import TremuxCore

struct HelloCommand: ShellCommand {
    let name = "hello"
    let summary = "print a greeting"
    func run(_ io: CommandInvocation) -> Int32 {
        io.print("hello, \(io.arguments.first ?? "world")")   // stdout
        return 0                                              // exit status
    }
}

struct GreetingsPackage: CommandPackage {      // a "package" is a bundle of commands
    let packageName = "greetings"
    var commands: [ShellCommand] { [HelloCommand()] }
}

shell.registry.install(GreetingsPackage())
```

`CommandInvocation` gives a command its arguments, stdin (from a pipe or `<`), helpers to
resolve paths against the working directory, and `isTerminal` so it can choose colors and
columns. The built-ins live in `Sources/TremuxCore/Commands/CoreUtils.swift`.

## Roadmap

- **Package manager (`pkg`)**: install command packages. Native Swift packages ship inside
  the app; downloadable ones will be scripts or WebAssembly modules run by an in-app
  WASM runtime (the a-Shell model), since iOS will not run downloaded native code.
- **Linux rootfs**: an iSH-style x86/ARM *interpreter* (no JIT) running an Alpine root
  filesystem, giving real `apk`, `bash`, `busybox` and friends at interpreted speed.
  With TrollStore or a JIT-enabled device, a faster translation path is possible.
- **ssh / scp / mosh**: built on [libssh2](https://libssh2.org) or SwiftNIO SSH.
- **git**: [libgit2](https://libgit2.org) commands (`clone`, `status`, `commit`, `push`).
- **python**: an embedded CPython build (as Pyto and a-Shell do), plus `lua`/`node` via WASM.
- Remote mode: streaming output for long-running commands, file transfer.
- Multiple sessions/tabs, themes and font size, hardware-keyboard shortcuts, a Files
  app provider, and Shortcuts actions.

## Known limitations (v0.1)

- No native binaries: only the built-in Swift commands run. There is no `/bin/sh`.
- Commands run synchronously on the main thread; there is no job control or Ctrl-C for a
  running command yet (none of the built-ins block).
- Globs expand only in the last path component (`docs/*.md` works, `*/x` does not).
- Long input lines that wrap past the screen width redraw imperfectly while editing.

## Contributing

Issues and pull requests are welcome. Every push and pull request runs the unit tests
and builds the `.ipa` on a macOS runner; tags `v*` publish a prerelease.

## License

[MIT](LICENSE) © 2026 Joshua Almeida. Termux is a trademark of its respective owners;
Tremux is an independent project that credits it only as inspiration.
