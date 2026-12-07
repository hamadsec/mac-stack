// mac-stack: a tiny tiling window manager for macOS.
// Menu-bar app; no network, no files written, no shell commands, no private APIs.
import Cocoa
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let tiler = Tiler()
    var statusItem: NSStatusItem!
    var permTimer: Timer?
    var started = false

    func applicationDidFinishLaunching(_ n: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.split.1x2",
                                           accessibilityDescription: "mac-stack")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        if AXIsProcessTrusted() {
            begin()
        } else {
            // Opens the system prompt that points to Privacy & Security → Accessibility.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            permTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                MainActor.assumeIsolated {
                    guard AXIsProcessTrusted() else { return }
                    t.invalidate()
                    self?.begin()
                }
            }
        }
    }

    private func begin() {
        guard !started else { return }
        started = true
        let t = tiler
        HotKeys.register(kVK_ANSI_Slash) { t.flip() }
        HotKeys.register(kVK_ANSI_T) { [weak self] in self?.toggleEnabled() }
        HotKeys.register(kVK_ANSI_F) { t.toggleFloat() }
        HotKeys.register(kVK_ANSI_Equal) { t.grow(0.05) }
        HotKeys.register(kVK_ANSI_Minus) { t.grow(-0.05) }
        HotKeys.register(kVK_ANSI_0) { t.equalize() }
        HotKeys.register(kVK_ANSI_R) { t.rescan() }
        HotKeys.register(kVK_UpArrow) { t.moveFocused(-1) }
        HotKeys.register(kVK_LeftArrow) { t.moveFocused(-1) }
        HotKeys.register(kVK_DownArrow) { t.moveFocused(1) }
        HotKeys.register(kVK_RightArrow) { t.moveFocused(1) }
        tiler.start()
    }

    // MARK: menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let trusted = AXIsProcessTrusted()
        let header = NSMenuItem(title: trusted ? "mac-stack ✓ working" : "mac-stack ⚠︎ needs Accessibility permission",
                                action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let settings = NSMenuItem(title: "Open Accessibility Settings…", action: #selector(openAccessibility),
                                  keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())

        let on = item("Tiling enabled", #selector(toggleEnabled), "t")
        on.state = tiler.enabled ? .on : .off
        menu.addItem(on)
        menu.addItem(.separator())
        menu.addItem(item("Flip layout on this screen", #selector(flip), "/"))
        menu.addItem(item("Equal sizes on this screen", #selector(equalize), "0"))
        menu.addItem(item("Float / unfloat focused window", #selector(toggleFloat), "f"))
        menu.addItem(item("Rescan windows", #selector(rescan), "r"))
        let hint = NSMenuItem(title: "⌃⌥ +/− resize · ⌃⌥ arrows reorder", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit mac-stack", action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
    }

    private func item(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.keyEquivalentModifierMask = [.control, .option]
        i.target = self
        i.isEnabled = started
        return i
    }

    /// Opens System Settings → Privacy & Security → Accessibility (local system URL, no network).
    @objc func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleEnabled() { tiler.setEnabled(!tiler.enabled) }
    @objc func flip() { tiler.flip() }
    @objc func equalize() { tiler.equalize() }
    @objc func toggleFloat() { tiler.toggleFloat() }
    @objc func rescan() { tiler.rescan() }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
    app.run()
}
