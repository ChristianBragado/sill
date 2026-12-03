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
