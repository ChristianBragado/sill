import Foundation
import StreamProtocol

/// The Apps drawer uses catalog window IDs rather than the name of an app or window.
struct AppDrawerCatalog {
    struct OpenApp: Identifiable {
        let id: String
        let name: String
        let windows: [WindowInfo]
    }

    let apps: [OpenApp]
    let currentWindowID: UInt32?

    init(windows: [WindowInfo], source: StreamSource, desktopFocus: UInt32?) {
        let groups = Dictionary(grouping: windows, by: \.bundleID)
        var seen = Set<String>()
        apps = windows.compactMap { window in
            guard seen.insert(window.bundleID).inserted, let group = groups[window.bundleID] else { return nil }
            return OpenApp(id: window.bundleID, name: window.appName, windows: group)
        }

        let candidate: UInt32?
        switch source {
        case .desktop: candidate = desktopFocus
        case .window(let id): candidate = id
        case .none: candidate = nil
        }
        currentWindowID = windows.contains { $0.id == candidate } ? candidate : nil
    }
}
