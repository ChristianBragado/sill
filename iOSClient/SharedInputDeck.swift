import SwiftUI

enum SharedInputMode: Hashable { case keyboard, trackpad }

/// When iOS reports a hinge, each half has one job. On a continuous display the
/// keyboard keeps a comfortable reach and the remaining space belongs to the Mac.
struct SharedInputDeck<Picture: View>: View {
    let size: CGSize
    let fold: FoldInfo
    let client: StreamClient
    let mode: SharedInputMode
    let choose: (SharedInputMode) -> Void
    let systemKeyboard: () -> Void
    let close: () -> Void
    @ViewBuilder let picture: () -> Picture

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

    private var deck: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Picker("Input surface", selection: Binding(get: { mode }, set: choose)) {
                    Text("Keyboard").tag(SharedInputMode.keyboard)
                    Text("Trackpad").tag(SharedInputMode.trackpad)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 242)
                Spacer(minLength: 0)
                Button(action: systemKeyboard) {
                    Label("System", systemImage: "globe").font(.subheadline.weight(.medium))
                }
                .accessibilityLabel("System keyboard")
                .accessibilityHint("Use dictation or your preferred input method.")
                Button(action: close) {
                    Image(systemName: "chevron.down").font(.body.weight(.semibold))
                        .frame(width: 42, height: 42)
                }
                .accessibilityLabel("Close input controls")
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 6)
            if mode == .keyboard {
                SharedKeyboardView(client: client)
            } else {
                Trackpad(send: client.sendInput,
                         setPointer: { client.setOwnPointer($0, from: .trackpad) },
                         feed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) },
                         onFingers: client.trackpadFingers,
                         latched: [], onModifiersConsumed: {},
                         sendGesture: { client.sendGesture($0, fingers: $1) })
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 12)
        .background(Palette.bar)
        .foregroundStyle(Palette.text)
    }
}
