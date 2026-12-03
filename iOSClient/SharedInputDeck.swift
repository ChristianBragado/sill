import SwiftUI

// The selected surface stays mounted beneath Apps and Mac Menus.
enum SharedInputMode: Hashable { case keyboard, trackpad }

/// When iOS reports a hinge, each half has one job. On a continuous display the
/// keyboard keeps a comfortable reach and the remaining space belongs to the Mac.
struct SharedInputDeck<Picture: View>: View {
    let size: CGSize
    let fold: FoldInfo
    let client: StreamClient
    let mode: SharedInputMode
    let choose: (SharedInputMode) -> Void
    let drawerOpen: Bool
    let menusOpen: Bool
    let openApps: () -> Void
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    let systemKeyboard: () -> Void
    let close: () -> Void
    @ViewBuilder let picture: () -> Picture

    @AccessibilityFocusState private var appsFocused: Bool

    var body: some View {
        if let band = fold.verticalBand {
            HStack(spacing: 0) {
                picture().frame(width: max(0, band.minX))
                Color.black.frame(width: band.width)
                deck
            }
        } else {
            VStack(spacing: 0) {
                if let band = fold.horizontalBand {
                    picture().frame(height: max(0, band.minY))
                    Color.black.frame(height: band.height)
                    deck
                } else {
                    picture()
                    deck.frame(height: min(352, max(0, size.height * (size.width > size.height ? 0.55 : 0.48))))
                }
            }
        }
    }

    private var acceptsInput: Bool { !drawerOpen && !menusOpen && !client.lockView }
    private var canNavigate: Bool { client.connected && client.lockWhy == nil && !client.lockView }

    private var deck: some View {
        VStack(spacing: 4) {
            toolbar
                .allowsHitTesting(!drawerOpen)
                .accessibilityHidden(drawerOpen)
            if mode == .keyboard {
                SharedKeyboardView(client: client, acceptsInput: acceptsInput)
            } else {
                Trackpad(send: client.sendInput,
                         setPointer: { client.setOwnPointer($0, from: .trackpad) },
                         feed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) },
                         onFingers: client.trackpadFingers,
                         latched: [], onModifiersConsumed: {},
                         sendGesture: { client.sendGesture($0, fingers: $1) },
                         acceptsInput: acceptsInput)
                    .accessibilityHidden(!acceptsInput)
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 12)
        .background(Palette.bar)
        .foregroundStyle(Palette.text)
        .onChange(of: drawerOpen) { wasOpen, open in
            if wasOpen && !open && canNavigate { appsFocused = true }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            if canNavigate {
                control("Apps", symbol: "magnifyingglass", accessibilityLabel: "Open the app list", action: openApps)
                    .accessibilityFocused($appsFocused)
                    .accessibilityIdentifier("shared-input-apps")
                if client.menus.hasMenus {
                    MacMenuButton(client: client, width: 50, height: 44, radius: 10, iconSize: 15, spacing: 2,
                                  onOpen: menusOpened, onClose: menusClosed)
                }
            }
            Spacer(minLength: 0)
            if mode == .keyboard {
                control("Trackpad", symbol: "rectangle.dashed", accessibilityLabel: "Switch to Trackpad") { choose(.trackpad) }
            } else {
                control("Keyboard", symbol: "keyboard", accessibilityLabel: "Switch to Keyboard") { choose(.keyboard) }
            }
            control("System", symbol: "globe", accessibilityLabel: "System keyboard", action: systemKeyboard)
                .accessibilityHint("Use dictation or your preferred input method.")
            BarButton(open: false, width: 44, height: 44, radius: 10, accessibilityLabel: "Close input controls", action: close) {
                Image(systemName: "chevron.down").font(.body.weight(.semibold))
            }
        }
        .padding(.horizontal, 6)
    }

    private func control(_ title: String, symbol: String, accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        BarButton(open: false, width: 52, height: 44, radius: 10, accessibilityLabel: accessibilityLabel, action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 15))
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.barLabel)
            }
        }
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}
