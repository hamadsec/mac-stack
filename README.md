# mac-stack

A small tiling window manager for macOS that you build yourself. It stacks the windows on each display top to bottom (or side by side). Drag the edge between two windows and its neighbour resizes to match.

## Build and run

```bash
./build.sh
open build/mac-stack.app
```

On first launch, macOS asks for **Accessibility** permission. Turn mac-stack on in System Settings → Privacy & Security → Accessibility. It starts tiling within 2 seconds.

**After every rebuild:** remove the old mac-stack entry from that list (the − button), then add it back and turn it on again. The app has a local ad-hoc signature (not signed by a registered developer) and the permission is tied to it. Each build gets a new signature, so macOS sees it as a new app.

To start it at login, add `build/mac-stack.app` in System Settings → General → Login Items.

## How it works

- Every normal window on a display joins that display's stack. Dialogs, popups, minimised and full-screen windows are ignored.
- **Resize:** drag the edge between two windows. The neighbour grows or shrinks as you drag.
- **Move:** drag a window by its title bar and drop it where you want it in the stack, on this display or the other one.
- Closing, minimising or hiding a window gives its space back to the others.

## Shortcuts (⌃ Control + ⌥ Option)

| Keys | Action |
|---|---|
| ⌃⌥ / | Flip this display between top-to-bottom and side-by-side |
| ⌃⌥ = / ⌃⌥ − | Grow or shrink the focused window |
| ⌃⌥ 0 | Make all windows on this display equal |
| ⌃⌥ ↑ ← / ↓ → | Move the focused window earlier or later in the stack |
| ⌃⌥ F | Float or unfloat the focused window (take it out of the stack) |
| ⌃⌥ R | Rescan and re-tile everything |
| ⌃⌥ T | Turn tiling on or off |

Settings such as the gap, minimum size, default layout and excluded apps live in `Config` at the top of `Sources/Tiler.swift`.

## Security notes

- **Accessibility permission only.** It is needed to move and resize other apps' windows. Shortcuts use Carbon `RegisterEventHotKey`, which receives only the registered shortcuts. It cannot see any other keystrokes, so Input Monitoring permission is not needed.
- **No network, no files written, no shell commands, no settings file, no private APIs.** Check with `grep -nE "URLSession|Process\(|system\(|popen|FileManager|_AX" Sources/*.swift`.
- **No dependencies.** It uses only Apple system frameworks.
