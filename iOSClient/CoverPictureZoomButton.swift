import SwiftUI

/// An explicit local picture magnifier for the upright Duo cover. The Mac's text ruler
/// keeps its existing control, and Read can still center a phrase the user has pointed at.
struct CoverPictureZoomButton: View {
    @ObservedObject var zoom: StreamZoomModel
    let client: StreamClient
    var width: CGFloat = 62
    var height: CGFloat = 44
    var enabled = true

    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var showsLevels = false

    var body: some View {
        Button { showsLevels.toggle() } label: {
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    Text("Aa").font(.system(size: 17, weight: .semibold))
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(zoom.zoom.isZoomed ? Palette.accent : Palette.text)
                Text(levelText(zoom.zoom.scale))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.barLabel)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .background(showsLevels ? Palette.controlOpen : Palette.control,
                        in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("Picture Zoom")
        .accessibilityValue(levelText(zoom.zoom.scale))
        .accessibilityHint("Choose how large the picture appears on this iPhone.")
        .accessibilityIdentifier("cover-picture-zoom")
        .accessibilityShowsLargeContentViewer { Label("Picture Zoom", systemImage: "magnifyingglass") }
        .popover(isPresented: $showsLevels, arrowEdge: .top) {
            levels
                .presentationCompactAdaptation(.popover)
        }
        .onChange(of: enabled) { _, available in
            if !available { showsLevels = false }
        }
    }

    private var levels: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(dynamicType.isAccessibilitySize ? "Zoom" : "Picture Zoom")
                    .font(.headline)
                    .accessibilityLabel("Picture Zoom")
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button { showsLevels = false } label: {
                    Group {
                        if dynamicType.isAccessibilitySize {
                            Image(systemName: "xmark").font(.system(size: 22, weight: .semibold))
                        } else {
                            Text("Done").font(.callout.weight(.semibold))
                        }
                    }
                    .foregroundStyle(Palette.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Done")
                .accessibilityIdentifier("cover-picture-zoom-done")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 8),
                                               count: dynamicType.isAccessibilitySize ? 2 : 3), spacing: 8) {
                ForEach(StreamZoom.PicturePreset.levels, id: \.self) { level in
                    levelButton(level)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text)
        .padding(12)
        .frame(width: 270)
        .preferredColorScheme(.dark)
    }

    private func levelButton(_ level: CGFloat) -> some View {
        let whole = level == StreamZoom.minScale
        let current = abs(zoom.zoom.scale - level) < 0.001
        return Button {
            client.cancelCoverWindowReading()
            zoom.setPictureZoom(level, video: client.videoSize, documentWindow: showsDocumentWindow)
        } label: {
            VStack(spacing: 2) {
                Text(levelText(level))
                    .font(.callout.weight(.semibold).monospacedDigit())
                if whole { Text("Reset").font(.caption) }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 4)
            .foregroundStyle(current ? Palette.accent : Palette.text)
            .background(current ? Palette.controlOpen : Palette.control,
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
            .overlay {
                if current {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Palette.accent, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityLabel(whole ? "Reset picture zoom to 1×" : levelText(level))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("cover-picture-zoom-level-\(Int(level * 100))")
    }

    private func levelText(_ level: CGFloat) -> String {
        Double(level).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private var showsDocumentWindow: Bool {
        guard case .window(let id) = client.active,
              let bundle = client.windows.first(where: { $0.id == id })?.bundleID,
              !bundle.isEmpty else { return false }
        return bundle.caseInsensitiveCompare("com.apple.finder") != .orderedSame
    }
}
