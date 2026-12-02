// Compile with Sources/SillHost/DesktopFitJournal.swift. Uses an isolated temporary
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
print("Desktop fit geometry, identity persistence, locking and interrupted journal checks passed.")
