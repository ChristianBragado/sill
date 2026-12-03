import Foundation

// A virtual display can also contain a single window. Only the Mac can confirm it is capturing
// this device's fitted desktop. Older hosts do not report that confirmation.
enum DesktopFitStatus: Equatable {
    case off, requested, active
    case fallback(String)

    init(requested: Bool, desktopSelected: Bool, confirmed: Bool?, note: String?) {
        guard requested else { self = .off; return }
        if let note {
            self = .fallback(note)
        } else if desktopSelected && confirmed == true {
            self = .active
        } else {
            self = .requested
        }
    }
}

/// The reconnect keeps only the user's choice for this paired Mac. The new stream measures its own viewport.
struct DesktopFitResume {
    private let macKey: Data

    init?(requested: Bool, lostConnection: Bool, pairedMacKey: Data?) {
        guard requested, lostConnection, let pairedMacKey else { return nil }
        macKey = pairedMacKey
    }

    func applies(automatic: Bool, pairedMacKey: Data?) -> Bool {
        automatic && macKey == pairedMacKey
    }
}
