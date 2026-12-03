import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError("FAIL: \(message)") }
}

let downloads = WindowInfo(id: 73, title: "Downloads", appName: "Finder", bundleID: "com.apple.finder", width: 800, height: 440)
let desktop = WindowInfo(id: 91, title: "Desktop", appName: "Finder", bundleID: "com.apple.finder", width: 800, height: 440)
let text = WindowInfo(id: 82, title: "Departure times", appName: "TextEdit", bundleID: "com.apple.TextEdit", width: 600, height: 420)
let windows = [downloads, text, desktop]

let desktopPick = AppDrawerCatalog(windows: windows, source: .desktop, desktopFocus: desktop.id)
expect(desktopPick.apps.map(\.name) == ["Finder", "TextEdit"], "An app appears where its first window was listed")
expect(desktopPick.apps[0].windows == [downloads, desktop], "Both Finder window titles and IDs are kept in stable order")
expect(desktopPick.apps[1].windows == [text], "An app with one window still has a direct target")
expect(desktopPick.currentWindowID == desktop.id, "Desktop focus identifies the second Finder window exactly")

let streamPick = AppDrawerCatalog(windows: windows, source: .window(downloads.id), desktopFocus: desktop.id)
expect(streamPick.currentWindowID == downloads.id, "The single-window source wins over desktop focus")

let oldHost = AppDrawerCatalog(windows: windows, source: .desktop, desktopFocus: nil)
expect(oldHost.currentWindowID == nil, "An old host leaves the desktop focus unknown")
expect(oldHost.apps[0].windows.count == 2, "An old host still has an explicit choice of Finder windows")

let removed = AppDrawerCatalog(windows: [downloads, text], source: .desktop, desktopFocus: desktop.id)
expect(removed.currentWindowID == nil, "A stale focus ID cannot select a missing window")
let empty = AppDrawerCatalog(windows: [], source: .none, desktopFocus: desktop.id)
expect(empty.apps.isEmpty && empty.currentWindowID == nil, "A locked or cleared catalog has no available window")

expect(oldHost.matchingWindowTitles("  Downl  ").map(\.id) == [downloads.id], "A title search opens the intended window directly")
expect(oldHost.matchingWindowTitles("FINDER").isEmpty, "An app name has no duplicate window result")
expect(oldHost.matchingWindowTitles("  ").isEmpty, "An empty search keeps the normal app list")

expect(AppDrawerCatalog.readsWindow(text, searchResult: true, onReadingCover: true, source: .desktop, desktopFitRequested: false),
       "The closed upright cover reads an exact document result from the ordinary desktop")
expect(!AppDrawerCatalog.readsWindow(text, searchResult: true, onReadingCover: true, source: .desktop, desktopFitRequested: true),
       "A requested or confirmed fitted desktop retains primary window selection within the desktop")
expect(AppDrawerCatalog.readsWindow(text, searchResult: true, onReadingCover: true, source: .window(downloads.id), desktopFitRequested: true),
       "An existing window stream can read an exact result even with a remembered Fit preference")
expect(!AppDrawerCatalog.readsWindow(downloads, searchResult: true, onReadingCover: true, source: .desktop, desktopFitRequested: false),
       "Finder keeps the desktop context for dragging")
expect(!AppDrawerCatalog.readsWindow(text, searchResult: false, onReadingCover: true, source: .desktop, desktopFitRequested: false),
       "App navigation keeps the regular selection")
expect(!AppDrawerCatalog.readsWindow(text, searchResult: true, onReadingCover: false, source: .desktop, desktopFitRequested: false),
       "Other postures keep their regular selection")
expect(!AppDrawerCatalog.readsWindow(text, searchResult: true, onReadingCover: true, source: .none, desktopFitRequested: false),
       "An empty stream leaves selection on its existing path")

print("app-drawer: grouped titles, stable IDs, exact current window and old hosts passed")
