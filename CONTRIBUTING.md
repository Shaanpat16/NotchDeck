# Contributing

Thanks for taking a look.

## Getting set up

```bash
git clone https://github.com/Shaanpat16/NotchDeck.git
cd NotchDeck
./install.sh
```

You need macOS 14+ and Xcode. The first build fetches SwiftTerm from GitHub.

For day-to-day work, `./build.sh --debug` compiles considerably faster.

## Before you open a pull request

- `swift build -c release` succeeds with no warnings
- The app launches and the notch opens on hover
- Anything touching permissions has been tested with the permission *denied*, not just granted — the failure path is where the bugs are

## House style

**Comments explain why, not what.** `// increment i` is noise. A comment earning its place says something the code cannot: a constraint you hit, an approach you tried that didn't work, a macOS behaviour that isn't obvious. Several of the more surprising decisions in this codebase are documented that way, and they're the comments worth imitating.

**Permissions degrade, they don't gate.** A missing permission disables one feature and says so plainly. It never blocks startup, and it never produces a control that silently does nothing.

**Animation goes through `Motion`.** Curves are named by purpose — `panel`, `popover`, `content`, `hover`, `value`. Don't inline a duration; add a case if none fits. Reduce Motion is handled there once, so nothing else has to remember.

**Nothing leaves the Mac.** The update check is the single network request the app makes, and it's switchable. Adding a second one needs a good reason and its own setting.

## Where things live

| Path | What |
|---|---|
| `Sources/NotchDeck/NotchController.swift` | Panel lifecycle, pointer tracking |
| `Sources/NotchDeck/NotchState.swift` | Tabs, services, open/close |
| `Sources/NotchDeck/Motion.swift` | Every animation curve |
| `Sources/NotchDeck/Services/` | One file per capability |
| `Sources/NotchDeck/Views/` | One file per pane |

## Releasing

Maintainers only:

```bash
./release.sh --version 1.1.0
```

Builds universal, signs with Developer ID, notarizes, staples, and produces a DMG and ZIP in `./release`. See the header of `release.sh` for the credentials it needs.
