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

    /// Keep Finder's folder context and ordinary app picks on their existing paths.
    static func readsWindow(_ window: WindowInfo, searchResult: Bool, onReadingCover: Bool,
                            source: StreamSource, desktopFitRequested: Bool) -> Bool {
        guard searchResult, onReadingCover, window.bundleID != "com.apple.finder" else { return false }
        switch source {
        case .desktop: return !desktopFitRequested
        case .window: return true
        case .none: return false
        }
    }

    /// App-name matches already have a row with access to all of that app's windows.
    func matchingWindowTitles(_ search: String) -> [WindowInfo] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return apps.filter { !$0.name.localizedStandardContains(query) }
            .flatMap(\.windows)
            .filter { $0.title.localizedStandardContains(query) }
    }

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
