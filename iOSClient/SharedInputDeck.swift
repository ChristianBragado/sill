import SwiftUI
import UIKit

// The selected surface stays mounted beneath Apps and Mac Menus.
enum SharedInputMode: Hashable { case keyboard, pictureKeyboard, trackpad }

/// When iOS reports a hinge, each half has one job. On a continuous display the
/// keyboard keeps a comfortable reach and the remaining space belongs to the Mac.
struct SharedInputDeck<Picture: View>: View {
    let size: CGSize
    let fold: FoldInfo
    let closedCover: Bool
    let client: StreamClient
    let mode: SharedInputMode
    let choose: (SharedInputMode) -> Void
    let drawerOpen: Bool
    let menusOpen: Bool
    let settingsOpen: Bool
    let openSettings: () -> Void
    let writeFromDesktop: () -> Void
    let openApps: () -> Void
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    let systemKeyboard: () -> Void
    let close: () -> Void
    @ViewBuilder let picture: () -> Picture

    @AccessibilityFocusState private var appsFocused: Bool
    @State private var draftToken: UUID?
    @State private var draftHasText = false
    @State private var draftEditor = CompositionDraftEditor()
    @ObservedObject private var keyboardFrame = KeyboardFrameMonitor.shared

    var body: some View {
        Group {
            if draftToken != nil {
                GeometryReader { geometry in
                    draftingLayout
                        .padding(.bottom, keyboardInset(in: geometry))
                }
            } else {
                sharedLayout
            }
        }
        .onAppear { draftToken = client.activeCompositionDraft }
        .onChange(of: drawerOpen) { wasOpen, open in
            if wasOpen && !open && canNavigate { appsFocused = true }
        }
        .onChange(of: client.activeCompositionDraft) { _, current in
            if draftToken != current {
                closeDraft()
                draftToken = current
            }
        }
        .onDisappear { closeDraft() }
    }

    @ViewBuilder private var sharedLayout: some View {
        if closedCover && mode == .keyboard {
            GeometryReader { geometry in
                SharedKeyboardView(client: client, acceptsInput: acceptsInput, cover: coverActions,
                                   occlusions: coverOcclusions(in: geometry))
            }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .background(Color(uiColor: CoverKeyboard.navy).ignoresSafeArea())
                .accessibilityHidden(drawerOpen || settingsOpen)
        } else if let band = fold.verticalBand {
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

    @ViewBuilder private var draftingLayout: some View {
        if let band = fold.verticalBand {
            HStack(spacing: 0) {
                picture().frame(width: max(0, band.minX))
                Color.black.frame(width: band.width)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    deck
                }
            }
        } else {
            VStack(spacing: 0) {
                picture()
                deck
            }
        }
    }

    private func keyboardInset(in geometry: GeometryProxy) -> CGFloat {
        let region = geometry.frame(in: .global)
        guard let keyboard = keyboardFrame.frame, region.height > 0,
              region.intersects(keyboard) else { return 0 }
        return max(0, region.maxY - keyboard.minY) * geometry.size.height / region.height
    }

    /// The camera occupies a small part of the former status strip. Its public reserved region
    /// is local to this geometry reader, including when the phone rotates to either side.
    private func coverOcclusions(in geometry: GeometryProxy) -> [CGRect] {
        if #available(iOS 27.1, *) {
            return geometry.reservedRegions(kind: .occlusion)
                .filter(\.isActive)
                .map { $0.frame.insetBy(dx: -4, dy: -4) }
        }
        return []
    }

    private var coverActions: CoverKeyboard.Actions {
        CoverKeyboard.Actions(isAvailable: { tool in
            switch tool {
            case .close, .split, .settings: return true
            case .menus: return canNavigate && client.menus.hasMenus
            case .write: return canNavigate && (client.canCompose || client.active == .desktop)
            case .apps, .system: return canNavigate
            }
        }, perform: { tool in
            switch tool {
            case .close: close()
            case .split: choose(.pictureKeyboard)
            case .apps: openApps()
            case .settings: openSettings()
            case .write: if client.canCompose { openDraft() } else { writeFromDesktop() }
            case .system: systemKeyboard()
            case .menus: break // The native pull-down receives this button's touches.
            }
        }, menuChanged: { open in
            if open { menusOpened() } else { menusClosed() }
        }, restoreAppsFocus: !drawerOpen, obscured: drawerOpen || settingsOpen)
    }

    private var acceptsInput: Bool { !drawerOpen && !menusOpen && !settingsOpen && !client.lockView }
    private var canNavigate: Bool { client.connected && client.lockWhy == nil && !client.lockView }

    private var deck: some View {
        VStack(spacing: 4) {
            toolbar
                .allowsHitTesting(!drawerOpen)
                .accessibilityHidden(drawerOpen)
            if draftToken != nil {
                draftRow
                    .allowsHitTesting(acceptsInput)
                    .accessibilityHidden(!acceptsInput)
            } else if mode != .trackpad {
                SharedKeyboardView(client: client, acceptsInput: acceptsInput)
            } else {
                Trackpad(send: client.sendInput,
                         setPointer: { client.setOwnPointer($0, from: .trackpad) },
                         feed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) },
                         onFingers: client.trackpadFingers,
                         latched: [], onModifiersConsumed: {},
                         sendGesture: { client.sendGesture($0, fingers: $1) },
                         sendDragButton: client.sendTrackpadDragButton,
                         acceptsInput: acceptsInput)
                    .accessibilityHidden(!acceptsInput)
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 12)
        .background(Palette.bar)
        .foregroundStyle(Palette.text)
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
            if mode != .trackpad {
                if closedCover && mode == .pictureKeyboard && draftToken == nil {
                    control("Expand", symbol: "arrow.up.left.and.arrow.down.right", accessibilityLabel: "Full-screen keyboard") {
                        choose(.keyboard)
                    }
                }
                if draftToken == nil && client.canCompose {
                    control("Write", symbol: "text.cursor", accessibilityLabel: "Write", action: openDraft)
                        .accessibilityHint("Draft text here before sending it to the Mac.")
                        .accessibilityIdentifier("shared-input-compose")
                }
                control("Trackpad", symbol: "rectangle.dashed", accessibilityLabel: "Switch to Trackpad") {
                    closeDraft()
                    choose(.trackpad)
                }
            } else {
                control("Keyboard", symbol: "keyboard", accessibilityLabel: "Switch to Keyboard") { choose(.keyboard) }
            }
            control("System", symbol: "globe", accessibilityLabel: "System keyboard") {
                closeDraft()
                systemKeyboard()
            }
                .accessibilityHint("Use dictation or your preferred input method.")
            BarButton(open: false, width: 44, height: 44, radius: 10, accessibilityLabel: "Close input controls", action: {
                closeDraft()
                close()
            }) {
                Image(systemName: "chevron.down").font(.body.weight(.semibold))
            }
        }
        .padding(.horizontal, 6)
    }

    private var draftRow: some View {
        HStack(spacing: 4) {
            CompositionDraftField(editor: draftEditor, hasText: $draftHasText)
                .frame(height: 44)
                .padding(.horizontal, 10)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
            Button { closeDraft() } label: {
                Text("Cancel").frame(minWidth: 50, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("shared-compose-cancel")
            Button(action: sendDraft) {
                Text("Send").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .disabled(!draftHasText)
            .accessibilityIdentifier("shared-compose-send")
        }
        .padding(.horizontal, 6)
    }

    private func openDraft() {
        draftToken = client.beginCompositionDraft()
    }

    private func sendDraft() {
        guard let token = draftToken, token == client.activeCompositionDraft,
              let text = draftEditor.field?.text, !text.isEmpty else { return }
        draftToken = nil
        draftHasText = false
        draftEditor.close(sending: true)
        client.sendCompositionDraft(text, token: token)
    }

    private func closeDraft() {
        guard let token = draftToken else { return }
        draftToken = nil
        draftHasText = false
        draftEditor.close(sending: false)
        client.cancelCompositionDraft(token)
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

@MainActor private final class CompositionDraftEditor {
    weak var field: CompositionDraftField.NativeField?

    func close(sending: Bool) {
        let field = self.field
        self.field = nil
        #if DEBUG
        if field?.markedTextRange != nil {
            CompositionProbe.record(sending ? "draft marked text chosen" : "draft marked text discarded")
        } else if !sending, field?.text?.isEmpty == false {
            CompositionProbe.record("draft discarded")
        }
        #endif
        field?.text = nil
        field?.resignFirstResponder()
    }
}

private struct CompositionDraftField: UIViewRepresentable {
    let editor: CompositionDraftEditor
    @Binding var hasText: Bool

    func makeUIView(context: Context) -> NativeField {
        let field = NativeField()
        field.placeholder = "Text to send"
        field.accessibilityLabel = "Text to send"
        field.accessibilityIdentifier = "shared-compose-text"
        field.font = UIFont.preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addAction(UIAction { [weak editor, weak field] _ in
            guard let field, editor?.field === field else { return }
            hasText = field.text?.isEmpty == false
        }, for: .editingChanged)
        editor.field = field
        DispatchQueue.main.async { [weak editor, weak field] in
            guard let field, editor?.field === field, field.window != nil else { return }
            field.becomeFirstResponder()
            #if DEBUG
            CompositionProbe.seed(field)
            #endif
        }
        return field
    }

    func updateUIView(_ uiView: NativeField, context: Context) {}

    final class NativeField: UITextField {
        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            let hadMark = markedTextRange != nil
            super.setMarkedText(markedText, selectedRange: selectedRange)
            #if DEBUG
            if !hadMark, markedTextRange != nil { CompositionProbe.record("draft marked text began") }
            #endif
            sendActions(for: .editingChanged)
        }
    }
}

#if DEBUG
enum CompositionProbe {
    private static var seeded = false

    static func record(_ action: String) {
        guard UserDefaults.standard.bool(forKey: "SillCompositionProbe") else { return }
        print("composition probe: \(action)")
    }

    /// An opt-in mark through the native responder for devices without a composing keyboard.
    @MainActor static func seed(_ field: UITextField) {
        guard UserDefaults.standard.bool(forKey: "SillCompositionSeed"), !seeded, field.isFirstResponder else { return }
        seeded = true
        let sample = "ni"
        field.setMarkedText(sample, selectedRange: NSRange(location: sample.utf16.count, length: 0))
        record(field.markedTextRange == nil ? "seed produced no mark" : "seed produced a native mark")
    }
}
#endif
