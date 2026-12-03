import AppKit
import ApplicationServices
import Darwin

/// Read WindowServer's Space membership and exact AX identity. These private bridge
/// symbols are optional. If macOS removes one, the coordinator can offer normal Desktop.
@MainActor
struct DesktopFitWindows {
    private typealias Connection = @convention(c) () -> UInt32
    private typealias ManagedSpaces = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private typealias WindowSpaces = @convention(c) (UInt32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias WindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias Token = @convention(c) (AXUIElement) -> Unmanaged<CFData>?
    private typealias Decode = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    nonisolated private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }
    }
    private let connection = symbol("CGSMainConnectionID", Connection.self)
    private let managed = symbol("CGSCopyManagedDisplaySpaces", ManagedSpaces.self)
    private let spaces = symbol("CGSCopySpacesForWindows", WindowSpaces.self)
    nonisolated private static let number = symbol("_AXUIElementGetWindow", WindowID.self)
    private let encode = symbol("_AXUIElementRemoteTokenCreate", Token.self)
    private let decode = symbol("_AXUIElementCreateWithRemoteToken", Decode.self)

    var available: Bool { connection != nil && managed != nil && spaces != nil && Self.number != nil && encode != nil && decode != nil }

    func activeSpace(_ display: String) -> UInt64? {
        guard let connection, let rows = managed?(connection())?.takeRetainedValue() as? [[String: Any]],
              let row = rows.first(where: { ($0["Display Identifier"] as? String) == display }),
              let current = row["Current Space"] as? [String: Any], current["type"] as? Int == 0 else { return nil }
        return current["ManagedSpaceID"] as? UInt64
    }

    /// A sticky window belongs to several Spaces. Moving it would disturb the others.
    func belongs(_ id: CGWindowID, to space: UInt64) -> Bool {
        spaceIDs(of: id) == [space]
    }

    /// A sticky window may be focused without moving it. Nil when Space membership is unavailable.
    func isInActiveSpace(_ id: CGWindowID, on display: CGDirectDisplayID) -> Bool? {
        guard let key = Self.uuid(display), let active = activeSpace(key), let ids = spaceIDs(of: id), !ids.isEmpty else { return nil }
        return ids.contains(active)
    }

    private func spaceIDs(of id: CGWindowID) -> [UInt64]? {
        guard let connection else { return nil }
        return spaces?(connection(), 0x7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [UInt64]
    }

    static func uuid(_ id: CGDirectDisplayID) -> String? {
        CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    }

    static var physical: [CGDirectDisplayID] {
        WindowCatalog.activeDisplayIDs().filter { CGDisplayVendorNumber($0) != VirtualStage.vendorID }
    }

    static var laptop: CGDirectDisplayID? {
        let ids = physical
        return ids.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? (ids.contains(CGMainDisplayID()) ? CGMainDisplayID() : ids.first)
    }

    nonisolated static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return number?(element, &id) == .success && id != 0 ? id : nil
    }

    func token(of element: AXUIElement) -> Data? {
        encode?(element)?.takeRetainedValue() as Data?
    }

    func element(_ data: Data, id: CGWindowID, owner: DesktopFitJournal.Owner) -> AXUIElement? {
        guard !data.isEmpty, let el = decode?(data as CFData)?.takeRetainedValue() else { return nil }
        AXUIElementSetMessagingTimeout(el, 0.35)
        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success, pid == owner.pid, Self.windowID(of: el) == id else { return nil }
        return el
    }

    func owner(_ pid: pid_t) -> DesktopFitJournal.Owner? {
        guard let app = NSRunningApplication(processIdentifier: pid), let bundle = app.bundleIdentifier else { return nil }
        if let date = app.launchDate { return .init(pid: pid, bundle: bundle, launched: date) }
        // Finder is launched by the system and NSRunningApplication omits its launch
        // date. The kernel still supplies the start time of that exact process.
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length, info.pbi_start_tvsec > 0 else { return nil }
        let start = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
        return .init(pid: pid, bundle: bundle, launched: Date(timeIntervalSince1970: start))
    }

    private func attribute(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    /// The app's exact keyboard window, with the main window as a fallback for apps that expose
    /// only that. The interaction caller throttles reads because this is synchronous AX IPC.
    func focusedWindowID(pid: pid_t) -> CGWindowID? {
        guard Self.number != nil else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        let names = [kAXFocusedWindowAttribute, kAXMainWindowAttribute]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(app, names as CFArray, [], &values) == .success,
              let values = values as? [CFTypeRef] else { return nil }
        for value in values where CFGetTypeID(value) == AXUIElementGetTypeID() {
            let element = value as! AXUIElement
            AXUIElementSetMessagingTimeout(element, 0.15)
            if let id = Self.windowID(of: element) { return id }
        }
        return nil
    }

    /// A shortcut must stop if the exact keyboard window cannot be confirmed.
    nonisolated static func exactFocusedWindowID(pid: pid_t) -> CGWindowID? {
        guard number != nil else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.15)
        return windowID(of: window)
    }

    nonisolated static func isFocused(pid: pid_t, window: CGWindowID) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(value as! AXUIElement, &focusedPID) == .success, focusedPID == pid else { return false }
        return exactFocusedWindowID(pid: pid) == window
    }

    func focus() -> DesktopFitJournal.Focus? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, let owner = owner(pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        if let value = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
            let el = value as! AXUIElement
            if let id = Self.windowID(of: el), let data = token(of: el) {
                return .init(owner: owner, windowID: id, token: data)
            }
        }
        return .init(owner: owner, windowID: nil, token: nil)
    }

    func restoreFocus(_ saved: DesktopFitJournal.Focus, listed: [CGWindowID: Row]) -> Bool {
        guard owner(saved.owner.pid) == saved.owner, let app = NSRunningApplication(processIdentifier: saved.owner.pid) else { return true }
        var target: AXUIElement?
        if let id = saved.windowID, let data = saved.token, let row = listed[id], row.pid == saved.owner.pid {
            // Never activate a window that has moved into another Space, nor its replacement.
            guard row.onScreen else { return true }
            if let live = exactElement(id, pid: row.pid) {
                guard token(of: live) == data else { return true }
                target = live
            } else { return false }
        }
        let current = focus()
        if current?.owner == saved.owner, target == nil || current?.token == saved.token { return true }
        if let target { _ = WindowSizer.raise(target); WindowSizer.makeKey(target) }
        _ = app.activate(options: [])
        return false // activation is asynchronous; the next recovery pass verifies focus
    }

    struct Row {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
        let onScreen: Bool
    }

    func rows(onScreenOnly: Bool) -> [Row]? {
        let options: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.compactMap(Self.row)
    }

    /// Look up one catalog window again before acting. Covered windows are still on screen.
    func visibleRow(_ id: CGWindowID, pid: pid_t) -> Row? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let info = list.first, let row = Self.row(info), row.id == id, row.pid == pid, row.onScreen,
              (info[kCGWindowAlpha as String] as? Double ?? 0) > 0 else { return nil }
        return row
    }

    private static func row(_ info: [String: Any]) -> Row? {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
              info[kCGWindowLayer as String] as? Int == 0,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), !frame.isEmpty else { return nil }
        return Row(id: id, pid: pid, frame: frame, onScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }

    /// Find the *exact* window, even if two TextEdit documents have the same title and frame.
    func exactElement(_ id: CGWindowID, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        guard let list = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        return list.first { el in
            AXUIElementSetMessagingTimeout(el, 0.35)
            return Self.windowID(of: el) == id
        }
    }

    func supported(_ el: AXUIElement, frame: CGRect) -> Bool {
        guard attribute(el, kAXRoleAttribute) as? String == kAXWindowRole,
              let kind = attribute(el, kAXSubroleAttribute) as? String,
              [kAXStandardWindowSubrole, kAXDialogSubrole, kAXSystemDialogSubrole].contains(kind),
              (attribute(el, kAXMinimizedAttribute) as? Bool) != true, !WindowSizer.isFullScreen(el) else { return false }
        guard frame.width >= 100, frame.height >= 45 else { return false }
        if kind == kAXStandardWindowSubrole {
            // macOS presents small title-bar helpers as standard AX windows too.
            guard frame.width >= 100, frame.height >= 100 else { return false }
            if (attribute(el, kAXTitleAttribute) as? String)?.lowercased().contains("layerprobe") == true { return false }
        }
        var movable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(el, kAXPositionAttribute as CFString, &movable) == .success && movable.boolValue
    }

    func eligibleApp(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
              let bundle = app.bundleIdentifier else { return false }
        return bundle != "com.apple.ScreenContinuity" && app.localizedName != "iPhone Mirroring"
    }
}
