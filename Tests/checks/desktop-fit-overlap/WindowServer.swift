// Test process only. The production stage calls these substitutes for WindowServer, AX and capture.
import Foundation
import CoreGraphics

final class TestWindow {
    let home = CGRect(x: 100, y: 120, width: 420, height: 300)
    lazy var frame = home
    var busy = false
    var busyLookups = 0
    var failAfterMove = false
    var clampedHome: CGRect?
    var hostWrites = 0
    let owner = DesktopFitJournal.Owner(pid: 42, bundle: "test.window", launched: Date())

    func move(to destination: CGRect) {
        hostWrites += 1
        frame = destination == home ? (clampedHome ?? home) : destination
    }
}

let window = TestWindow()
var currentDisplay: VirtualDisplay?
private var nextDisplayID: UInt32 = 100

func AXIsProcessTrusted() -> Bool { true }
func CGPreflightScreenCaptureAccess() -> Bool { true }
func CGDisplayBounds(_ id: UInt32) -> CGRect {
    if id == 1 { return CGRect(x: 0, y: 0, width: 1440, height: 900) }
    guard let display = currentDisplay, id == display.displayID else { preconditionFailure("Unknown display") }
    return display.bounds
}
func CGDisplayIsOnline(_ id: UInt32) -> boolean_t { currentDisplay?.displayID == id ? 1 : 0 }
func CGDisplayVendorNumber(_ id: UInt32) -> UInt32 { DesktopDisplays.sillVendor }
func CGDisplayModelNumber(_ id: UInt32) -> UInt32 { DesktopDisplays.desktopProduct }

final class VirtualDisplay {
    let displayID: UInt32, widthPt: Int, heightPt: Int, refreshHz: Double, currentScale: Int
    var onTerminated: (() -> Void)?
    var bounds: CGRect { CGRect(x: -widthPt, y: 0, width: widthPt, height: heightPt) }
    var pixelSize: (Int, Int) { (widthPt * currentScale, heightPt * currentScale) }

    init(name: String, widthPt: Int, heightPt: Int, scale: Int, refreshHz: Double,
         vendorID: UInt32, productID: UInt32, serialNum: UInt32) throws {
        precondition(currentDisplay == nil && window.frame == window.home, "Fit staged over unfinished restoration")
        self.widthPt = widthPt
        self.heightPt = heightPt
        self.refreshHz = refreshHz
        currentScale = scale
        displayID = nextDisplayID
        nextDisplayID += 1
        currentDisplay = self
    }
    func waitUntilOnline(timeout: TimeInterval) async -> Bool { true }
    func destroy() {
        precondition(currentDisplay === self && CGDisplayBounds(1).contains(window.frame), "Destroyed display before window returned")
        currentDisplay = nil
    }
}
// Our display always accepts its requested mode. Fail the check if the host ever tries another.
func CGDisplayCopyAllDisplayModes(_ id: UInt32, _ options: CFDictionary?) -> CFArray? {
    preconditionFailure("Unexpected mode enumeration")
}
func CGDisplaySetDisplayMode(_ id: UInt32, _ mode: CGDisplayMode?, _ options: CFDictionary?) -> CGError {
    preconditionFailure("Unexpected mode switch")
}
struct NSRunningApplication {
    let localizedName: String? = nil
    init?(processIdentifier: pid_t) { return nil }
}

enum VirtualStage {
    static let vendorID = DesktopDisplays.sillVendor
    static func usableArea(of id: UInt32) -> CGRect? { CGDisplayBounds(id) }
}
struct SCDisplay { let displayID: UInt32 }
final class WindowCatalog {
    var stageDisplayIDs = Set<UInt32>()
    struct Content { let displays: [SCDisplay] }
    static func shareableContent(excludingDesktopWindows: Bool, onScreenWindowsOnly: Bool, timeout: TimeInterval) async -> Content? {
        Content(displays: currentDisplay.map { [SCDisplay(displayID: $0.displayID)] } ?? [])
    }
}

struct DesktopFitWindows {
    struct Row {
        let id: UInt32 = 5, pid = window.owner.pid, onScreen = true
        var frame: CGRect { window.frame }
    }
    static let physical: [UInt32] = [1]
    static let laptop: UInt32? = 1
    let available = true
    static func uuid(_ id: UInt32) -> String? { String(id) }
    func rows(onScreenOnly: Bool) -> [Row]? { [Row()] }
    func owner(_ pid: pid_t) -> DesktopFitJournal.Owner? { window.owner }
    func exactElement(_ id: UInt32, pid: pid_t) -> TestWindow? {
        if window.busy {
            window.busyLookups += 1
            return nil
        }
        return window
    }
    func token(of element: TestWindow) -> Data? { Data([5]) }
    func element(_ token: Data, id: UInt32, owner: DesktopFitJournal.Owner) -> TestWindow? { window }
    func focus() -> DesktopFitJournal.Focus? { nil }
    func restoreFocus(_ focus: DesktopFitJournal.Focus, listed: [UInt32: Row]) -> Bool { true }
    func activeSpace(_ display: String) -> UInt64? { 1 }
    func belongs(_ id: UInt32, to space: UInt64) -> Bool { true }
    func eligibleApp(_ pid: pid_t) -> Bool { true }
    func supported(_ element: TestWindow, frame: CGRect) -> Bool { true }
}

struct WindowSizer {
    struct Placement {
        let windowID: UInt32, pid: pid_t, element: TestWindow, originalFrame: CGRect, appName: String, title: String
    }
    static func isFullScreen(_ element: TestWindow) -> Bool { false }
    static func frame(of element: TestWindow) -> CGRect? {
        if element.failAfterMove && element.frame != element.home {
            element.failAfterMove = false
            return nil // AX window stopped responding immediately after the first staging write.
        }
        return element.frame
    }
    static func liveBounds(of id: UInt32) -> CGRect? { window.frame }
    static func setPosition(_ element: TestWindow, _ position: CGPoint) -> Bool {
        element.move(to: CGRect(origin: position, size: element.frame.size))
        return true
    }
    func move(_ placement: Placement, to frame: CGRect) -> Bool {
        placement.element.move(to: frame)
        return true
    }
}
