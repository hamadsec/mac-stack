// The tiling engine: keeps one stack of windows per display and lays them out.
import Cocoa
import ApplicationServices

enum Config {
    static let gap: CGFloat = 6                 // pixels between windows and screen edges
    static let minLength: CGFloat = 80          // smallest a window may be made along the stack axis
    static let defaultOrientation: Orientation = .vertical
    static let reconcileInterval: TimeInterval = 2
    static let excludedBundleIDs: Set<String> = [
        "com.apple.Spotlight",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
    ]
}

enum Orientation {
    case vertical    // windows stacked top to bottom
    case horizontal  // windows side by side

    mutating func flip() { self = (self == .vertical) ? .horizontal : .vertical }
}

final class Stack {
    var windows: [Win] = []
    var weights: [CGFloat] = []   // share of the screen each window gets
    var orientation: Orientation

    init(_ o: Orientation) { orientation = o }

    var vertical: Bool { orientation == .vertical }
    func index(of w: Win) -> Int? { windows.firstIndex(of: w) }

    func normalize() {
        let s = weights.reduce(0, +)
        if s > 0 { weights = weights.map { $0 / s } }
    }

    func remove(at i: Int) {
        windows.remove(at: i)
        weights.remove(at: i)
    }

    func insert(_ w: Win, at i: Int) {
        let avg = weights.isEmpty ? 1 : weights.reduce(0, +) / CGFloat(weights.count)
        windows.insert(w, at: i)
        weights.insert(avg, at: i)
    }
}

/// C callback for AX notifications; forwards to the Tiler instance.
private let axCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let tiler = Unmanaged<Tiler>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    MainActor.assumeIsolated { tiler.handle(element, name) }
}

@MainActor
final class Tiler {
    private(set) var enabled = true
    private var stacks: [CGDirectDisplayID: Stack] = [:]
    private var floating = Set<Win>()
    private var registered = Set<Win>()
    private var observers: [pid_t: AXObserver] = [:]
    private var expected: [Win: CGRect] = [:]   // where we last put each window
    private var lastSet: [Win: Date] = [:]       // when we last moved each window ourselves
    private var pendingReconcile = false
    private var reconcileWork: DispatchWorkItem?
    private var timer: Timer?
    private var mouseTimer: Timer?
    private var dragWin: Win?
    private var dragResized = false
    private var lastLive = Date.distantPast

    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    private var mouseDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }

    // MARK: lifecycle

    func start() {
        // Never block for long on an unresponsive app.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)

        let nc = NSWorkspace.shared.notificationCenter
        let soon: (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleReconcile() }
        }
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app { self?.observe(app) }
                // New apps often open their first window a moment after launching.
                for d in [0.3, 1.0, 2.5] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                        MainActor.assumeIsolated { self?.reconcile() }
                    }
                }
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let pid = app?.processIdentifier { self?.unobserve(pid) }
                self?.scheduleReconcile()
            }
        }
        for name in [NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main, using: soon)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayoutAll() }
        }

        timer = Timer.scheduledTimer(withTimeInterval: Config.reconcileInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        reconcile()
    }

    // MARK: app / window observation

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard observers[pid] == nil, pid != getpid() else { return }
        var obs: AXObserver?
        guard AXObserverCreate(pid, axCallback, &obs) == .success, let obs else { return }
        let appEl = AXUIElementCreateApplication(pid)
        for n in [kAXWindowCreatedNotification,
                  kAXFocusedWindowChangedNotification,
                  kAXWindowDeminiaturizedNotification,
                  kAXApplicationHiddenNotification,
                  kAXApplicationShownNotification] {
            AXObserverAddNotification(obs, appEl, n as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
    }

    private func unobserve(_ pid: pid_t) {
        guard let obs = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        registered = registered.filter { $0.pid != pid }
    }

    private func register(_ w: Win) {
        guard !registered.contains(w), let obs = observers[w.pid] else { return }
        for n in [kAXWindowMovedNotification,
                  kAXWindowResizedNotification,
                  kAXWindowMiniaturizedNotification,
                  kAXUIElementDestroyedNotification] {
            AXObserverAddNotification(obs, w.el, n as CFString, refcon)
        }
        registered.insert(w)
    }

    fileprivate func handle(_ el: AXUIElement, _ n: String) {
        guard enabled else { return }
        switch n {
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            // Only react to the user's own mouse drags; our own moves happen with the button up.
            guard mouseDown, let w = Win(el), let (id, _, _) = locate(w) else { return }
            if dragWin == nil { dragWin = w; dragResized = false }
            guard dragWin == w else { return }
            startMouseWatch()
            if n == kAXWindowResizedNotification {
                dragResized = true
                // Live-adjust neighbours while dragging (throttled to ~30 fps).
                if Date().timeIntervalSince(lastLive) > 0.033, let a = AX.frame(w.el) {
                    lastLive = Date()
                    if resizeFromUser(w, in: id, actual: a) {
                        apply(id, skip: w)
                        expected[w] = a
                    }
                }
            }
        default:
            scheduleReconcile()
        }
    }

    // MARK: drag handling

    private func startMouseWatch() {
        guard mouseTimer == nil else { return }
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.mouseDown else { return }
                t.invalidate()
                self.mouseTimer = nil
                self.dragEnded()
            }
        }
    }

    private func dragEnded() {
        defer { if pendingReconcile { reconcile() } }
        guard let w = dragWin else { return }
        dragWin = nil
        guard let (id, _, _) = locate(w), let a = AX.frame(w.el) else { return }
        if dragResized {
            resizeFromUser(w, in: id, actual: a)
            apply(id)
        } else if let e = expected[w], abs(a.minX - e.minX) > 2 || abs(a.minY - e.minY) > 2 {
            moveFromUser(w, from: id)
        }
    }

    /// Turn a user's edge-drag into new sizes for the window and its neighbour(s).
    @discardableResult
    private func resizeFromUser(_ w: Win, in id: CGDirectDisplayID, actual a: CGRect) -> Bool {
        guard let st = stacks[id], st.windows.count > 1, let i = st.index(of: w), let e = expected[w]
        else { return false }
        let v = st.vertical
        let aStart = v ? a.minY : a.minX, aEnd = v ? a.maxY : a.maxX
        let eStart = v ? e.minY : e.minX, eEnd = v ? e.maxY : e.maxX
        var L = layout(st, id).map { v ? $0.height : $0.width }
        guard L.count == st.windows.count else { return false }
        var changed = false
        if i > 0, abs(aStart - eStart) > 1 {
            changed = shift(&L, boundary: i - 1, by: aStart - eStart) || changed
        }
        if i < L.count - 1, abs(aEnd - eEnd) > 1 {
            changed = shift(&L, boundary: i, by: aEnd - eEnd) || changed
        }
        if changed {
            st.weights = L
            st.normalize()
        }
        return changed
    }

    /// Move the boundary between slot k and k+1 by d pixels, respecting minimum sizes.
    private func shift(_ L: inout [CGFloat], boundary k: Int, by d: CGFloat) -> Bool {
        let m = Config.minLength
        let dd = max(-(L[k] - m), min(L[k + 1] - m, d))
        guard abs(dd) > 0.5 else { return false }
        L[k] += dd
        L[k + 1] -= dd
        return true
    }

    /// A window was dragged by its title bar: drop it into the slot under the mouse,
    /// possibly on another display.
    private func moveFromUser(_ w: Win, from id: CGDirectDisplayID) {
        let p = Screens.mouseAX()
        guard let src = stacks[id], let i = src.index(of: w),
              let target = Screens.screen(containingAX: p) else { return }
        let tid = Screens.id(target)
        if tid != id, let full = stacks[tid], full.windows.count >= maxSlots(full, tid) {
            apply(id) // target display is full; snap back
            return
        }
        src.remove(at: i)
        let dst = stack(for: tid)
        let axis = dst.vertical ? p.y : p.x
        let idx = layout(dst, tid).filter { (dst.vertical ? $0.midY : $0.midX) < axis }.count
        dst.insert(w, at: idx)
        apply(id)
        if tid != id { apply(tid) }
    }

    // MARK: reconcile (discover windows, drop dead ones)

    private func scheduleReconcile() {
        reconcileWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        reconcileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func reconcile() {
        guard enabled, AXIsProcessTrusted() else { return }
        if mouseDown { pendingReconcile = true; return }
        pendingReconcile = false

        var visible: [Win] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular, !app.isHidden, app.processIdentifier != getpid(),
                  !Config.excludedBundleIDs.contains(app.bundleIdentifier ?? "")
            else { continue }
            observe(app)
            for el in AX.windows(of: app.processIdentifier) where AX.isTileable(el) {
                visible.append(Win(el, pid: app.processIdentifier))
            }
        }
        let visibleSet = Set(visible)
        var changed = Set<CGDirectDisplayID>()

        // Keep sizes the user set by hand, even if the drag itself was not noticed.
        for (id, st) in stacks where absorbUserSizes(st) { changed.insert(id) }

        // Forget displays that were unplugged; their windows get re-placed below.
        let liveIDs = Set(NSScreen.screens.map(Screens.id))
        for id in stacks.keys where !liveIDs.contains(id) { stacks[id] = nil }

        // Drop windows that closed, minimised, hid, went full screen, or were floated.
        for (id, st) in stacks {
            for i in st.windows.indices.reversed() {
                let w = st.windows[i]
                if !visibleSet.contains(w) || floating.contains(w) {
                    st.remove(at: i)
                    expected[w] = nil
                    lastSet[w] = nil
                    changed.insert(id)
                }
            }
        }

        // Add new windows to the stack of the display they are on, in on-screen order.
        let known = Set(stacks.values.flatMap { $0.windows })
        var fresh: [CGDirectDisplayID: [(Win, CGRect)]] = [:]
        for w in visible where !known.contains(w) && !floating.contains(w) {
            guard let f = AX.frame(w.el),
                  let s = Screens.screen(containingAX: CGPoint(x: f.midX, y: f.midY)) else { continue }
            register(w)
            fresh[Screens.id(s), default: []].append((w, f))
        }
        for (id, list) in fresh {
            let st = stack(for: id)
            let sorted = list.sorted { st.vertical ? $0.1.midY < $1.1.midY : $0.1.midX < $1.1.midX }
            // Cap the stack so every slot keeps at least minLength; extra windows stay untiled.
            // Stops an app that opens hundreds of windows from producing zero/negative sizes.
            let cap = maxSlots(st, id)
            for (w, _) in sorted where st.windows.count < cap { st.insert(w, at: st.windows.count) }
            changed.insert(id)
        }

        registered = registered.intersection(visibleSet)
        floating = floating.filter { AX.frame($0.el) != nil } // forget closed floating windows
        for id in changed { apply(id) }
    }

    // MARK: layout

    private func stack(for id: CGDirectDisplayID) -> Stack {
        if let st = stacks[id] { return st }
        let st = Stack(Config.defaultOrientation)
        stacks[id] = st
        return st
    }

    /// If windows are not the size we last gave them (the user resized one), adopt their
    /// real sizes as the new layout instead of snapping them back.
    private func absorbUserSizes(_ st: Stack) -> Bool {
        guard st.windows.count > 1 else { return false }
        let now = Date()
        var lens: [CGFloat] = []
        var differs = false
        for w in st.windows {
            // Skip while our own recent moves are still settling.
            if let t = lastSet[w], now.timeIntervalSince(t) < 0.6 { return false }
            guard let e = expected[w] else { return false }
            let a = AX.frame(w.el) ?? e   // closed windows: keep their old share until removed
            let la = st.vertical ? a.height : a.width
            let le = st.vertical ? e.height : e.width
            if abs(la - le) > 3 { differs = true }
            lens.append(max(la, Config.minLength))
        }
        guard differs else { return false }
        st.weights = lens
        st.normalize()
        return true
    }

    private func maxSlots(_ st: Stack, _ id: CGDirectDisplayID) -> Int {
        guard let screen = Screens.screen(id: id) else { return 0 }
        let g = Config.gap
        let area = Screens.toAX(screen.visibleFrame).insetBy(dx: g, dy: g)
        let len = st.vertical ? area.height : area.width
        return max(1, Int((len + g) / (Config.minLength + g)))
    }

    private func layout(_ st: Stack, _ id: CGDirectDisplayID) -> [CGRect] {
        guard let screen = Screens.screen(id: id), !st.windows.isEmpty else { return [] }
        let g = Config.gap
        let area = Screens.toAX(screen.visibleFrame).insetBy(dx: g, dy: g)
        st.normalize()
        let n = CGFloat(st.windows.count)
        let total = (st.vertical ? area.height : area.width) - g * (n - 1)
        var cursor = st.vertical ? area.minY : area.minX
        return st.weights.map { wt in
            let len = (total * wt).rounded()
            defer { cursor += len + g }
            return st.vertical
                ? CGRect(x: area.minX, y: cursor, width: area.width, height: len)
                : CGRect(x: cursor, y: area.minY, width: len, height: area.height)
        }
    }

    private func apply(_ id: CGDirectDisplayID, skip: Win? = nil) {
        guard let st = stacks[id] else { return }
        let rects = layout(st, id)
        let now = Date()
        for (w, r) in zip(st.windows, rects) where w != skip {
            expected[w] = r
            lastSet[w] = now
            AX.setFrame(w, r)
        }
        guard skip == nil else { return }
        // Apps may refuse a size (minimum widths etc.). Record what they actually took,
        // so the next user drag is measured against reality.
        let ws = st.windows
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for w in ws where self.expected[w] != nil {
                    if let f = AX.frame(w.el) { self.expected[w] = f }
                }
            }
        }
    }

    private func relayoutAll() {
        reconcile()
        for id in stacks.keys { apply(id) }
    }

    // MARK: helpers for commands

    private func locate(_ w: Win) -> (CGDirectDisplayID, Stack, Int)? {
        for (id, st) in stacks {
            if let i = st.index(of: w) { return (id, st, i) }
        }
        return nil
    }

    private func focusedWindow() -> Win? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        guard let el = AX.element(appEl, kAXFocusedWindowAttribute) else { return nil }
        return Win(el, pid: app.processIdentifier)
    }

    /// The display the user is working on: the focused window's, else the one under the mouse.
    private func currentDisplay() -> CGDirectDisplayID? {
        if let w = focusedWindow(), let (id, _, _) = locate(w) { return id }
        return Screens.screen(containingAX: Screens.mouseAX()).map(Screens.id)
    }

    // MARK: commands (menu + hotkeys)

    func setEnabled(_ on: Bool) {
        enabled = on
        if on { rescan() }
    }

    func flip() {
        guard enabled, let id = currentDisplay() else { return }
        stack(for: id).orientation.flip()
        apply(id)
    }

    func equalize() {
        guard enabled, let id = currentDisplay(), let st = stacks[id] else { return }
        st.weights = Array(repeating: 1, count: st.windows.count)
        apply(id)
    }

    /// Grow (positive) or shrink (negative) the focused window by a fraction of the screen.
    func grow(_ fraction: CGFloat) {
        guard enabled, let w = focusedWindow(), let (id, st, i) = locate(w), st.windows.count > 1 else { return }
        var L = layout(st, id).map { st.vertical ? $0.height : $0.width }
        let total = L.reduce(0, +)
        let others = total - L[i]
        let newLen = min(max(L[i] + total * fraction, Config.minLength),
                         total - Config.minLength * CGFloat(L.count - 1))
        let delta = newLen - L[i]
        for j in L.indices where j != i { L[j] -= delta * (L[j] / others) }
        L[i] = newLen
        st.weights = L
        apply(id)
    }

    /// Move the focused window one slot earlier (-1) or later (+1) in its stack.
    func moveFocused(_ dir: Int) {
        guard enabled, let w = focusedWindow(), let (id, st, i) = locate(w) else { return }
        let j = i + dir
        guard st.windows.indices.contains(j) else { return }
        st.windows.swapAt(i, j)
        apply(id)
    }

    func toggleFloat() {
        guard enabled, let w = focusedWindow() else { return }
        if floating.remove(w) != nil {
            reconcile()
        } else {
            floating.insert(w)
            if let (id, st, i) = locate(w) {
                st.remove(at: i)
                expected[w] = nil
                apply(id)
            }
        }
    }

    /// Forget all positions and re-tile everything from what is on screen now.
    func rescan() {
        for st in stacks.values {
            st.windows.removeAll()
            st.weights.removeAll()
        }
        expected.removeAll()
        lastSet.removeAll()
        reconcile()
    }
}
