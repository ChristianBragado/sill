// Compile with DesktopFitJournal and StageRelease. Uses an isolated temporary
// directory. Nothing in this check reads, moves or focuses an actual Mac window.
import Foundation

func check(_ condition: Bool, _ reason: String) {
    guard condition else { fatalError(reason) }
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--crash" {
    let store = DesktopFitStore(directory: URL(fileURLWithPath: CommandLine.arguments[2]))
    try store.lock()
    let journal = DesktopFitJournal(session: UUID(), source: "fixture", space: 17, focus: nil, windows: [])
    try store.write(journal)
    // This isolated child dies holding the journal lock, exactly as a killed host does.
    kill(getpid(), SIGKILL)
    fatalError("child survived SIGKILL")
}

let raw = CGSize(width: 844, height: 390)
check(DesktopFitGeometry.size(raw) == raw, "Duo crop must keep its actual points")
check(DesktopFitGeometry.size(CGSize(width: 160, height: 120)) == CGSize(width: 320, height: 240), "small viewport aspect")
check(DesktopFitGeometry.size(CGSize(width: 8000, height: 4000)) == CGSize(width: 4096, height: 2048), "large viewport aspect")
for invalid in [CGSize.zero, CGSize(width: CGFloat.nan, height: 100), CGSize(width: 1, height: 1e200)] {
    check(DesktopFitGeometry.size(invalid) == nil, "invalid or unrepresentable viewport")
}
let laptop = CGRect(x: -1512, y: 0, width: 1512, height: 982)
let stage = CGRect(x: 2560, y: 24, width: 844, height: 366)
let bottomRight = CGRect(x: laptop.maxX - 500, y: laptop.maxY - 300, width: 500, height: 300)
let leftDisplay = CGRect(x: -977, y: 30, width: 800, height: 518)
check(!DesktopFitGeometry.contains(CGRect(x: -977, y: 96, width: 878, height: 436), in: leftDisplay), "Finder right edge extends off the fitted display")
check(DesktopFitGeometry.contains(CGRect(x: -977, y: 96, width: 800, height: 436), in: leftDisplay), "settled Finder frame fits all edges")
let fitted = DesktopFitGeometry.fit(bottomRight, from: laptop, into: stage)
check(fitted.maxX == stage.maxX && fitted.maxY == stage.maxY, "relative placement across displays")
check(fitted.size == bottomRight.size, "a fitting window keeps its point size")
check(DesktopFitGeometry.fit(laptop, from: laptop, into: stage) == stage, "oversize window stays inside the usable frame")

// Model the ChatGPT failure using the same durable policy the production AX writer consults.
let target = CGRect(x: -1450, y: 65, width: 900, height: 600)
let clamped = CGRect(x: -1400, y: 80, width: 992, height: 720)
let manual = clamped.offsetBy(dx: 123, dy: 35)
let away = CGRect(x: 2600, y: 40, width: 780, height: 366)
let start = Date(timeIntervalSinceReferenceDate: 800)
let secondMonitor = CGRect(x: 0, y: 0, width: 1920, height: 1080)
typealias Recovery = DesktopFitJournal.Recovery
func decision(_ recovery: Recovery, _ listed: CGRect, _ ax: CGRect, _ seconds: Double) -> Recovery.Step {
    recovery.step(listed: listed, ax: ax, target: target, display: laptop, physical: [laptop, secondMonitor], now: start.addingTimeInterval(seconds))
}
var repair = Recovery()
check(decision(repair, away, away, 0) == .restoreFrame, "original frame gets one complete attempt")
check(decision(repair, clamped, clamped, 0) == .restoreFrame, "a new repair still attempts original geometry on the source")
repair.writes = 1
repair.lastWriteAt = start
for time in 0...200 {
    check(decision(repair, clamped, clamped, Double(time)) == .accept, "clamped window stays on source display")
    check(decision(repair, manual, manual, Double(time)) == .accept, "manual placement supersedes the old geometry")
}
check(decision(repair, away, target, 10) == .wait, "wait for WindowServer's delayed commit")
check(decision(repair, manual, away, 10) == .wait, "conflicting physical-display observations cause no writes")
check(decision(repair, away, away, 0.9) == .wait, "a slow first restore gets a settle interval")
check(decision(repair, away, away, 1) == .rescuePosition, "a stranded window gets a position-only rescue")
repair.writes = 2
repair.lastWriteAt = start.addingTimeInterval(1)
check(decision(repair, away, away, 6.9) == .wait, "back off if the app refuses a rescue")
check(decision(repair, away, away, 7) == .rescuePosition, "one final rescue for a recovered app")
repair.writes = 3
repair.lastWriteAt = start.addingTimeInterval(7)
for time in [8.0, 300, 86400] {
    check(decision(repair, away, away, time) == .wait, "exhausted recovery is read-only")
}
check(decision(repair, manual, manual, 9) == .accept, "a formerly blocked window can finish without more writes")
let huge = CGRect(x: -1500, y: 45, width: 3800, height: 1100)
check(decision(repair, huge, huge, 9) == .accept, "reachable title bar of oversized window counts as home")

var returned = Recovery()
returned.reachedHome = true
returned.writes = 1
returned.lastWriteAt = start
let movedToMonitor = CGRect(x: 300, y: 50, width: 900, height: 600)
check(decision(returned, movedToMonitor, movedToMonitor, 100) == .accept, "the user owns a returned window on their second monitor")
check(decision(returned, away, movedToMonitor, 100) == .wait, "mixed virtual and physical observations issue no write")
check(decision(returned, away, away, 100) == .rescuePosition, "a returned window shifted back onto the virtual stage is still rescued")
check(decision(repair, movedToMonitor, movedToMonitor, 100) == .wait, "an exhausted restore with no confirmed arrival cannot claim success on another display")

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let first = DesktopFitStore(directory: directory)
let second = DesktopFitStore(directory: directory)
try first.lock()
do {
    try second.lock()
    fatalError("two writers acquired the store")
} catch { }
let owner = DesktopFitJournal.Owner(pid: 12, bundle: "fixture", launched: Date(timeIntervalSinceReferenceDate: 123))
let window = DesktopFitJournal.Window(owner: owner, id: 5, token: Data([1, 2, 3]), frame: bottomRight, display: "laptop", displayBounds: laptop)
let original = DesktopFitJournal(session: UUID(), source: "laptop", space: 42, focus: .init(owner: owner, windowID: 5, token: window.token), windows: [window])
try first.write(original)
first.unlock()
try second.lock()
let saved = try second.read()!
check(saved.session == original.session && saved.space == 42 && saved.windows.count == 1, "survives writer exit")
check(saved.windows[0].owner == owner && saved.windows[0].frame == bottomRight && saved.focus?.token == window.token, "exact identity and frame")
check(saved.windows[0].recovery == nil, "a pre-fix journal without recovery fields still opens")
var exhausted = saved
exhausted.windows[0].recovery = repair
try second.write(exhausted)
second.unlock()
try second.lock()
let afterRestart = try second.read()!.windows[0].recovery!
check(decision(afterRestart, away, away, 2000) == .wait, "reloading the same journal cannot mint new writes")
check(decision(afterRestart, manual, manual, 2000) == .accept, "reloading leaves current home geometry alone")
// Model a crash after the focus intent is written but before an async activation completes.
// A new host must not take focus from the app the user selected while it was away.
var focusLedger = exhausted
let eligibleFocus = try second.takeFocus(from: &focusLedger)
check(eligibleFocus?.owner == owner && focusLedger.focus == nil, "only the first eligible pass can activate")
let repeatedFocus = try second.takeFocus(from: &focusLedger)
check(repeatedFocus == nil, "repeated recovery cannot raise the app again")
second.unlock()
try second.lock()
var restartedFocus = try second.read()!
let afterCrashFocus = try second.takeFocus(from: &restartedFocus)
check(afterCrashFocus == nil, "restart preserves the consumed focus intent")
let permissions = try FileManager.default.attributesOfItem(atPath: second.file.path)[.posixPermissions] as? NSNumber
check(permissions?.intValue == 0o600, "the journal is private")
var update = saved
update.windows.append(.init(owner: owner, id: 8, token: Data([4]), frame: fitted, display: "laptop", displayBounds: laptop))
try second.write(update)
let updated = try second.read()
check(updated?.windows.count == 2 && updated?.windows.first?.frame == bottomRight, "atomic enrollment preserves the original records")
try Data("broken journal".utf8).write(to: second.file)
do {
    _ = try second.read()
    fatalError("corrupt journal accepted")
} catch { }
check(FileManager.default.fileExists(atPath: second.file.path), "unreadable recovery is preserved")
try second.clear()
let cleared = try second.read()
check(cleared == nil, "idempotent clean state")
second.unlock()
let child = Process()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = ["--crash", directory.path]
try child.run()
child.waitUntilExit()
check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "test host died during its session")
try second.lock()
let interrupted = try second.read()
check(interrupted?.space == 17, "a fresh host reclaimed the lock and read the killed writer’s journal")
print("Desktop fit geometry, bounded recovery, identity persistence, locking and interrupted journal checks passed.")
