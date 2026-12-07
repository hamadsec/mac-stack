// Thin wrappers over the public macOS Accessibility (AX) API.
// No private APIs are used anywhere in mac-stack.
import Cocoa
import ApplicationServices

/// A window owned by another app, identified by its AX element.
struct Win: Hashable {
    let el: AXUIElement
    let pid: pid_t

    init(_ el: AXUIElement, pid: pid_t) {
        self.el = el
        self.pid = pid
    }

    init?(_ el: AXUIElement) {
        var p: pid_t = 0
        guard AXUIElementGetPid(el, &p) == .success else { return nil }
        self.init(el, pid: p)
    }

    static func == (a: Win, b: Win) -> Bool { CFEqual(a.el, b.el) }
    func hash(into h: inout Hasher) { h.combine(CFHash(el)) }
}

enum AX {
    static func raw(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
    }

    static func string(_ el: AXUIElement, _ attr: String) -> String? {
        raw(el, attr) as? String
    }

    static func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        (raw(el, attr) as? NSNumber)?.boolValue
    }

    static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = raw(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        return (raw(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    /// Frame in AX coordinates (origin = top-left of the primary display, y grows down).
    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = raw(el, kAXPositionAttribute), let s = raw(el, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    /// Only normal, resizable, visible document windows get tiled.
    /// Dialogs, sheets, popups, minimised and full-screen windows are left alone.
    static func isTileable(_ el: AXUIElement) -> Bool {
        guard string(el, kAXRoleAttribute) == kAXWindowRole,
              string(el, kAXSubroleAttribute) == kAXStandardWindowSubrole,
              bool(el, kAXMinimizedAttribute) != true,
              bool(el, "AXFullScreen") != true
        else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(el, kAXSizeAttribute as CFString, &settable) == .success,
              settable.boolValue
        else { return false }
        return true
    }

    static func setFrame(_ w: Win, _ r: CGRect) {
        if let cur = frame(w.el),
           abs(cur.minX - r.minX) < 1, abs(cur.minY - r.minY) < 1,
           abs(cur.width - r.width) < 1, abs(cur.height - r.height) < 1 {
            return // already there; avoid needless notifications
        }
        // Some apps animate AX-driven moves when "enhanced UI" is on; switch it off briefly.
        let app = AXUIElementCreateApplication(w.pid)
        let enhanced = bool(app, "AXEnhancedUserInterface") == true
        if enhanced {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        var pt = r.origin
        var sz = r.size
        if let sv = AXValueCreate(.cgSize, &sz), let pv = AXValueCreate(.cgPoint, &pt) {
            // size → position → size: lets a window cross displays without being clamped.
            AXUIElementSetAttributeValue(w.el, kAXSizeAttribute as CFString, sv)
            AXUIElementSetAttributeValue(w.el, kAXPositionAttribute as CFString, pv)
            AXUIElementSetAttributeValue(w.el, kAXSizeAttribute as CFString, sv)
        }
        if enhanced {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}

enum Screens {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Convert an AppKit rect (origin bottom-left) to AX coordinates (origin top-left).
    static func toAX(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func id(_ s: NSScreen) -> CGDirectDisplayID {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func screen(id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { Self.id($0) == id }
    }

    static func screen(containingAX p: CGPoint) -> NSScreen? {
        let all = NSScreen.screens
        if let hit = all.first(where: { toAX($0.frame).contains(p) }) { return hit }
        func dist(_ s: NSScreen) -> CGFloat {
            let r = toAX(s.frame)
            return hypot(r.midX - p.x, r.midY - p.y)
        }
        return all.min { dist($0) < dist($1) }
    }

    static func mouseAX() -> CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: primaryHeight - m.y)
    }
}
