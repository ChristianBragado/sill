import SwiftUI

/// The upright cover's local magnifier. A preset previews its crop in place.
struct CoverZoomControl: View {
    struct ReadingAction {
        let title: String
        let symbol: String
        let hint: String
        let perform: () -> Void
    }

    let scale: CGFloat
    var reading: ReadingAction?
    var width: CGFloat = 62
    var height: CGFloat = 44
    var enabled = true
    var usesSheetAtAccessibilitySizes = false
    let setLevel: (CGFloat) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var showsLevels = false

    var body: some View {
        Group {
            if usesSheetAtAccessibilitySizes && dynamicType.isAccessibilitySize {
                button.sheet(isPresented: $showsLevels) {
                    ScrollView {
                        levels.frame(maxWidth: .infinity)
                    }
                    .presentationDragIndicator(.visible)
                }
            } else {
                button.popover(isPresented: $showsLevels, arrowEdge: .top) {
                    levels.presentationCompactAdaptation(.popover)
                }
            }
        }
        .onChange(of: enabled) { _, available in
            if !available { showsLevels = false }
        }
    }

    private var button: some View {
        Button { showsLevels.toggle() } label: {
            VStack(spacing: 2) {
                Text("Aa")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(scale > StreamZoom.minScale ? Palette.accent : Palette.text)
                Text(levelText(scale))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.barLabel)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .background(showsLevels ? Palette.controlOpen : Palette.control,
                        in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .accessibilityLabel("Picture Zoom")
        .accessibilityValue(levelText(scale))
        .accessibilityHint("Open reading, zoom levels and whole view.")
        .accessibilityIdentifier("cover-picture-zoom")
        .accessibilityShowsLargeContentViewer { Label("Picture Zoom", systemImage: "magnifyingglass") }
    }

    private var levels: some View {
        VStack(spacing: 8) {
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

            if let reading {
                Button {
                    reading.perform()
                    showsLevels = false
                } label: {
                    Label(reading.title, systemImage: reading.symbol)
                        .font(.callout.weight(.semibold))
                        .modifier(ZoomChoice(selected: false))
                }
                .accessibilityHint(reading.hint)
                .accessibilityIdentifier("cover-picture-zoom-read")
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 8),
                                      count: 3), spacing: 8) {
                ForEach(StreamZoom.PicturePreset.levels.dropFirst(), id: \.self) { level in
                    levelButton(level)
                }
            }

            levelButton(StreamZoom.minScale, whole: true)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text)
        .padding(12)
        .frame(width: dynamicType.isAccessibilitySize ? 304 : 270)
        .preferredColorScheme(.dark)
        .accessibilityAction(.escape) { showsLevels = false }
    }

    private func levelButton(_ level: CGFloat, whole: Bool = false) -> some View {
        let current = abs(scale - level) < 0.001
        return Button {
            setLevel(level)
            if whole { showsLevels = false }
        } label: {
            Text(whole ? "1× Whole View" : levelText(level))
                .font(.callout.weight(.semibold).monospacedDigit())
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .modifier(ZoomChoice(selected: current))
        }
        .accessibilityLabel(whole ? "Reset to 1×, whole view" : levelText(level))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("cover-picture-zoom-level-\(Int(level * 100))")
    }

    private func levelText(_ level: CGFloat) -> String {
        Double(level).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private struct ZoomChoice: ViewModifier {
        let selected: Bool

        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? Palette.accent : Palette.text)
                .background(selected ? Palette.controlOpen : Palette.control,
                            in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Palette.accent, lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

struct CoverPictureZoomButton: View {
    @ObservedObject var zoom: StreamZoomModel
    let client: StreamClient
    var allowsReading = false
    var width: CGFloat = 62
    var height: CGFloat = 44
    var enabled = true

    var body: some View {
        CoverZoomControl(scale: zoom.zoom.scale, reading: reading, width: width, height: height, enabled: enabled) { level in
            client.cancelCoverWindowReading()
            zoom.setPictureZoom(level, video: client.videoSize, documentWindow: showsDocumentWindow)
        }
    }

    private var reading: CoverZoomControl.ReadingAction? {
        guard allowsReading else { return nil }
        let window = client.focusedCatalogWindowID != nil
        return .init(title: window ? "Focus" : "Read",
                     symbol: window ? "text.magnifyingglass" : "arrow.up.left.and.arrow.down.right",
                     hint: window ? "Magnify the window near your last tap." : "Magnify the desktop near the pointer.") {
            client.cancelCoverWindowReading()
            zoom.startReading(.init(intent: client.readingIntent, pointer: client.readingPointer, kind: window ? .window : .desktop),
                              video: client.videoSize, logicalSize: client.readingSize)
        }
    }

    private var showsDocumentWindow: Bool {
        guard case .window(let id) = client.active,
              let bundle = client.windows.first(where: { $0.id == id })?.bundleID,
              !bundle.isEmpty else { return false }
        return bundle.caseInsensitiveCompare("com.apple.finder") != .orderedSame
    }
}
