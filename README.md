<div align="center">

# Mac Stack

**Your Mac's windows in a tidy stack: drag one edge and its neighbour follows.**

[![Runs on macOS](https://img.shields.io/badge/runs_on-macOS-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![No network](https://img.shields.io/badge/network-none-34A853)](#why-you-can-trust-it)
[![Status: works](https://img.shields.io/badge/status-works-34A853)](../../commits)

<img src="docs/hero.svg" alt="Overlapping windows on a Mac display become one tidy stack, and dragging the edge between two windows resizes both" width="100%">

</div>

Mac Stack is a small tiling window manager for macOS that you build yourself. It stacks the windows on each display top to bottom, or side by side. Drag the edge between two windows and the neighbour resizes to match. Close, minimise or hide a window and the others take its space.

## How it works

<img src="docs/how-it-works.svg" alt="Mac Stack finds the normal windows on each display, gives each a share of the space, places them, then follows your drags" width="100%">

Each window holds a share of its display, not a fixed size, so the stack still fits when a window closes or you plug in another display. When you resize a window by hand, Mac Stack keeps your size and adjusts the neighbour. It does not snap the window back. macOS tells it when windows change, and it also re-checks every 2 seconds in case a change was missed.

## Why you can trust it

| | |
|---|---|
| 🏠 **Runs only on your Mac** | You build it from source with [`build.sh`](build.sh), which downloads nothing and links three Apple frameworks. The code in [`Sources/`](Sources) has no network calls, writes no files, runs no shell commands and uses no private APIs. The check below should print nothing. |
| 🔑 **One permission: Accessibility** | Apple says this permission lets an app [access and control your Mac](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac), including your contacts, calendar and other information. That covers reading what other apps show, clicking and typing for you. [`Sources/AX.swift`](Sources/AX.swift) uses it only to read each window's kind, position and size, to set position and size, and to pause one animation setting during a move. It never reads a window's title or contents, and never clicks or types. |
| ⌨️ **Sees only its own shortcuts** | [`Sources/HotKeys.swift`](Sources/HotKeys.swift) registers the shortcuts in the table below with macOS and is called only for those. It never sees your other keystrokes, so it needs no Input Monitoring permission. |
| 🛡️ **Other code cannot borrow the permission** | [`build.sh`](build.sh) signs the app with the hardened runtime, so macOS refuses to load injected or unsigned libraries into it. The build stops if that protection is missing. |
| 📄 **Four files to read** | Everything is in the four Swift files in [`Sources/`](Sources), with no dependencies. Read them before you grant access. |

```bash
grep -nE "URLSession|Process\(|system\(|popen|FileManager|_AX" Sources/*.swift   # prints nothing
```

## Install

You need: a Mac on macOS 13 or later, with the Xcode command line tools (`xcode-select --install`).

1. Get the code: `git clone https://github.com/hamadsec/mac-stack.git && cd mac-stack`
2. Build it: `./build.sh`
3. Start it: `open build/mac-stack.app`
4. macOS asks for **Accessibility** permission. Turn mac-stack on in **System Settings → Privacy & Security → Accessibility**.

Done. Your windows snap into a stack within 2 seconds. A split-rectangle icon appears in the menu bar (there is no Dock icon), and its menu says **mac-stack ✓ working**.

**To remove it:** choose **Quit mac-stack** in its menu, remove mac-stack from the Accessibility list (the **−** button) and from Login Items if you added it, then delete the folder. It keeps no settings file, so nothing else is left behind.

<details>
<summary><b>Start it at login</b></summary>

Add `build/mac-stack.app` in **System Settings → General → Login Items**.
</details>

## Commands

Hold **⌃ Control + ⌥ Option** and press a key. The menu bar icon offers the same actions, except resize and reorder.

| Keys | What it does |
|---|---|
| ⌃⌥ / | Flips this display between top-to-bottom and side-by-side. |
| ⌃⌥ = and ⌃⌥ − | Grows or shrinks the focused window by 5% of the stack. |
| ⌃⌥ 0 | Makes all windows on this display equal. |
| ⌃⌥ ↑ ← and ⌃⌥ ↓ → | Moves the focused window earlier or later in the stack. |
| ⌃⌥ F | Floats or unfloats the focused window (takes it out of the stack). |
| ⌃⌥ R | Rescans and re-tiles everything. |
| ⌃⌥ T | Turns tiling on or off. |

With the mouse: drag the edge between two windows to resize both, or drag a window by its title bar and drop it where you want it in the stack, on this display or another one.

## Settings

Edit `Config` at the top of [`Sources/Tiler.swift`](Sources/Tiler.swift), then build again.

| Setting | Default | What it does |
|---|---|---|
| `gap` | `6` | Pixels between windows and around the screen edges. |
| `minLength` | `80` | The smallest height a window can be made in a top-to-bottom stack, or width in a side-by-side one, in pixels. |
| `defaultOrientation` | `.vertical` | How a display starts: `.vertical` is top to bottom, `.horizontal` is side by side. |
| `reconcileInterval` | `2` | Seconds between checks for windows that opened or closed. |
| `excludedBundleIDs` | Spotlight, Control Center, Notification Center | Apps whose windows are never tiled. Add an app's bundle ID to leave it alone. |

## Good to know

- **Every rebuild needs the permission again.** macOS ties the permission to the app's signature, and each build gets a new local one. Remove the old mac-stack entry from the Accessibility list, then add it back and turn it on.
- **Only normal windows are stacked.** Dialogs, popups, minimised and full-screen windows are left alone. To leave out a normal window too, float it with ⌃⌥ F.
- **A display can fill up.** Every window keeps at least `minLength`, so once a display has no room for another, extra windows stay untiled, and a window dragged there from another display snaps back. Close or float a window to make room.
- **Some apps refuse a size.** A window with its own minimum size can stay bigger than its slot. Float it, or give it more room with ⌃⌥ =.
- **A shortcut can already be taken.** If another app holds one of these key combinations, that shortcut does nothing in Mac Stack. Use the menu bar icon, or free the keys in the other app.
- **The layout is not saved.** Sizes, flips and floated windows live in memory only, so they reset when you quit. Change `Config` for a different starting layout.

## Found a problem?

[Open an issue](../../issues) and say what you saw and what you expected.

## License

[MIT](LICENSE)
