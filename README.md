<div align="center">

<img src="docs/icon.png" width="128" alt="NotchDeck">

# NotchDeck

**The space around your Mac's notch, put to work.**

Media controls, a file shelf, clipboard history, system stats and a terminal — all one hover away.

[![Download](https://img.shields.io/badge/Download-latest%20release-blue?style=for-the-badge)](https://github.com/Shaanpat16/NotchDeck/releases/latest)
[![CI](https://github.com/Shaanpat16/NotchDeck/actions/workflows/ci.yml/badge.svg)](https://github.com/Shaanpat16/NotchDeck/actions/workflows/ci.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](https://www.apple.com/macos/)
[![MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

<!-- Add a screenshot or a short screen recording here — it does more than the
     rest of this README combined. Drop the file in and reference it:
     <img src="docs/hero.png" width="700"> -->

</div>

---

## Install

**[Download the latest release](https://github.com/Shaanpat16/NotchDeck/releases/latest)**, open the `.dmg`, and drag NotchDeck to Applications.

That's the whole thing. No Terminal, no Xcode, no compiling. Signed and notarized by Apple, so it opens without warnings.

Works on Apple Silicon and Intel, macOS 14 or later. **A notch is not required** — without one the panel sits under the menu bar instead.

A setup window opens the first time you launch it and walks through the rest.

<details>
<summary><b>Or build it from source</b></summary>

```bash
git clone https://github.com/Shaanpat16/NotchDeck.git
cd NotchDeck
./install.sh
```

Needs Xcode from the App Store — open it once to accept the licence. The script checks your Mac, creates a local signing certificate, compiles, installs to `/Applications` and launches.

The certificate step matters more than it sounds: without it, every rebuild changes the app's identity and macOS quietly revokes the permissions you granted yesterday.

</details>

**Uninstalling:** drag it to the Trash, or run `./uninstall.sh` from the source folder for a complete removal including preferences, saved history, the Keychain entry and the permission grants.

---

## Opening it

NotchDeck has no Dock icon. Four ways in:

| | |
|---|---|
| **Hover the notch** | Opens after a moment, closes 2.5s after you move away — from any tab, no clicking required. Both timings adjustable. |
| **Menu bar icon** | Every tab and every switch. If you lose the notch, it's here. |
| **A hotkey** | Assign shortcuts to any tab, plus a hold-to-open radial menu at the pointer. |
| **Drag a file onto it** | Drops straight onto the shelf. |

---

## What's in it

| | |
|---|---|
| **Media** | Now playing with artwork, scrubbing and controls for Music and Spotify. |
| **Shelf** | Drag files up to park them, drag back out anywhere. Convert images, AirDrop from the shelf. |
| **Clipboard** | Searchable history of what you've copied, optionally locked behind Touch ID. |
| **Stats** | CPU, memory, disk, network — plus battery for your Mac, AirPods, mouse and keyboard. |
| **Calendar** | Your next meeting counts down in the collapsed notch; today's agenda inside. |
| **Terminal** | A real login shell, one hover away. |
| **Claude** | A prompt box wired to the `claude` CLI, or the API with your own key. |
| **Desk** | Empty trash, toggle dark mode, hide others, close all apps, display profiles, hotkeys, appearance. |

Plus a hold-to-summon **radial menu** at the pointer, a **desktop dashboard** above the wallpaper, and an optional **split deck** beside your Dock for recent downloads.

---

## Permissions

Nothing is required. Each one switches on a specific feature, and the app works without any of them.

| Permission | What it enables | Without it |
|---|---|---|
| **Accessibility** | Reading where your Dock icons are | No split deck |
| **Automation** | Controlling Music and Spotify | Track info still shows; buttons don't work |
| **Calendar** | Your schedule | No calendar peek or agenda |

Grant them from the menu bar icon → **Setup & Permissions**, which shows live state and updates the moment you flip a switch in System Settings.

---

## Privacy

- Clipboard history, shelf contents and preferences never leave your Mac.
- Content marked `org.nspasteboard.ConcealedType` — what password managers use — is never recorded.
- Your Anthropic API key, if you add one, lives in the login Keychain and never on disk in plaintext.
- Two network requests exist in the entire app: the Claude tab when you type in it, and a once-a-day update check that can be switched off.
- No analytics, no telemetry, no accounts.

---

## Troubleshooting

**Nothing happened after installing.** It's a menu bar app — no Dock icon, no window. Look for the notch-shaped icon at the top right.

**The notch won't open on hover.** Check *Open on Hover* in the menu bar menu. The hover target is deliberately narrow so grabbing a window near the top of the screen doesn't trigger it.

**Music controls don't respond.** Automation needs a player already running before macOS will even ask for permission. Open Music, then Setup & Permissions → Allow.

**"I granted a permission and it still says no."** macOS only re-reads Accessibility when a process *launches*. Granting it to a running app does nothing until it restarts — Setup & Permissions offers a Restart button exactly when this applies.

**"It worked, then broke after I rebuilt it."** Only affects source builds. An ad-hoc signature is a hash of the binary, so every rebuild looks like a different app to macOS and silently voids yesterday's grants — the row stays visible and ticked in System Settings while pointing at an identity that no longer exists. `./install.sh` sets up a stable certificate that prevents this. If you're already in that state, run it, then remove NotchDeck from the System Settings list with the **–** button and add it back once.

**The build fails on `swift package resolve`.** The first build fetches SwiftTerm from GitHub and needs a network connection.

Still stuck? [Open an issue](https://github.com/Shaanpat16/NotchDeck/issues/new/choose).

---

## Contributing

Bug reports, ideas and pull requests are all welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for how things are laid out and the handful of conventions worth knowing.

## Licence

[MIT](LICENSE). Built with [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).
