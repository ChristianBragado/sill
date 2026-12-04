import SwiftUI
import StreamProtocol

struct OfflinePractice: View {
    var onProgress: (PracticeLesson, PracticeOutcome) -> Void = { _, _ in }
    var onClose: (() -> Void)?
    let onFinish: ([PracticeLesson: PracticeOutcome]) -> Void

    @State private var lesson: PracticeLesson? = .read
    @State private var outcomes: [PracticeLesson: PracticeOutcome] = [:]
    @State private var reading = PracticeReading()
    @StateObject private var zoom = StreamZoomModel()
    @State private var edit = PracticeEdit()
    @State private var editReseed = 0
    @State private var fileMove = PracticeFileMove()
    @State private var editPointer = CGPoint(x: 0.39, y: 0.53)
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let carryingInstruction = "The file preview shows what you picked up. Slide on the keys to move it over Trips."

    init(onProgress: @escaping (PracticeLesson, PracticeOutcome) -> Void = { _, _ in },
         onClose: (() -> Void)? = nil,
         onFinish: @escaping ([PracticeLesson: PracticeOutcome]) -> Void) {
        self.onProgress = onProgress
        self.onClose = onClose
        self.onFinish = onFinish
    }

    var body: some View {
        GeometryReader { proxy in
            let twoColumns = proxy.size.width >= 560 && proxy.size.width > proxy.size.height
                && !typeSize.isAccessibilitySize && lesson != nil && lesson != .read
            ViewThatFits(in: .vertical) {
                content(twoColumns: twoColumns)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    content(twoColumns: twoColumns)
                }
                .clipped()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .id(lesson)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.bar.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func content(twoColumns: Bool) -> some View {
        VStack(spacing: 14) {
            header
            if let lesson {
                if twoColumns && outcomes[lesson] == nil {
                    HStack(alignment: .top, spacing: 16) {
                        exercise(lesson, paneHeight: 137)
                            .frame(maxWidth: .infinity)
                        keyboard(for: lesson)
                            .frame(height: 184)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    exercise(lesson, paneHeight: lesson == .read ? 172 : 120)
                }
                if outcomes[lesson] == .completed {
                    primary("Continue", symbol: "arrow.right") { advance(from: lesson) }
                        .accessibilityIdentifier("practice-continue")
                } else if lesson != .read && !twoColumns {
                    keyboard(for: lesson)
                        .frame(height: typeSize.isAccessibilitySize ? 400 : 250)
                }
            } else {
                recap
            }
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) {
                closeButton
                headerLabel.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 2)
                skipButton
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    closeButton
                    Spacer(minLength: 2)
                    skipButton
                }
                headerLabel
            }
        }
    }

    private var headerLabel: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Offline practice")
                .font(.headline)
            if let lesson, let index = PracticeLesson.allCases.firstIndex(of: lesson) {
                Text("Lesson \(index + 1) of \(PracticeLesson.allCases.count)")
                    .font(.caption)
                    .foregroundStyle(Palette.barLabel)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var closeButton: some View {
        if let onClose {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Palette.control, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close practice")
            .accessibilityIdentifier("practice-close")
        }
    }

    @ViewBuilder private var skipButton: some View {
        if let lesson, outcomes[lesson] == nil {
            Button {
                record(.skipped, lesson: lesson)
                advance(from: lesson)
            } label: {
                Text("Skip")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip lesson")
            .accessibilityIdentifier("practice-skip")
        }
    }

    private func exercise(_ lesson: PracticeLesson, paneHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(lesson.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            switch lesson {
            case .read:
                ReadPracticeScene(model: reading, zoom: zoom, height: paneHeight,
                                  onRead: startReading, onLevel: chooseZoom, onAnswer: { reading.answer($0) })
            case .edit:
                editInstruction
                EditPracticeScene(edit: edit, pointer: editPointer, onSelect: selectEdit)
                    .frame(height: paneHeight)
                    .overlay(alignment: .topTrailing) {
                        if edit.canReset {
                            Button {
                                edit = PracticeEdit()
                                editPointer = CGPoint(x: 0.39, y: 0.53)
                                editReseed += 1
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 17))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color(hex: 0x524839))
                            .accessibilityLabel("Reset note")
                        }
                    }
            case .drag:
                ZStack(alignment: .topLeading) {
                    if fileMove.carrying {
                        // Keep the keyboard in place when the drop instruction replaces the longer guidance.
                        Text(Self.carryingInstruction)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                    Text(dragInstruction)
                        .accessibilityLabel(spokenDragInstruction)
                }
                .font(.subheadline)
                .foregroundStyle(Palette.barLabel)
                .fixedSize(horizontal: false, vertical: true)
                FilePracticeScene(fileMove: fileMove)
                    .frame(height: paneHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editInstruction: some View {
        Group {
            if typeSize.isAccessibilitySize {
                ZStack(alignment: .topLeading) {
                    if !edit.isCorrect {
                        // Text can wrap differently as the instruction changes. Keep the keys in place.
                        ForEach(PracticeEdit.editingInstructions, id: \.self) { instruction in
                            Text(instruction)
                                .hidden()
                                .accessibilityHidden(true)
                        }
                    }
                    Text(edit.instruction)
                }
            } else {
                Text(edit.instruction)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .font(.subheadline)
        .foregroundStyle(Palette.barLabel)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func keyboard(for lesson: PracticeLesson) -> some View {
        PracticeKeyboardView(anchor: lesson == .edit ? editPointer : fileMove.pointer,
                             reseed: lesson == .edit ? editReseed : fileMove.reseed,
                             confirmed: lesson == .drag && fileMove.carrying) { event in
            guard outcomes[lesson] == nil else { return }
            switch lesson {
            case .edit:
                if case let .pointer(action, x, y) = event {
                    editPointer = CGPoint(x: x, y: y)
                    if action == .leftDown { selectEdit(editPointer) }
                } else {
                    edit.apply(event)
                    if edit.isCorrect { record(.completed, lesson: .edit) }
                }
            case .drag:
                fileMove.apply(event)
                if fileMove.movedFile { record(.completed, lesson: .drag) }
            case .read: break
            }
        }
        .id(lesson)
    }

    private var dragInstruction: String {
        if fileMove.movedFile { return "Route Map is in Trips." }
        if fileMove.hoveringDestination { return "Tap Drop to move Route Map into Trips." }
        if fileMove.carrying { return Self.carryingInstruction }
        if fileMove.holding { return "No file was picked up. Tap Release or Cancel to try again." }
        switch fileMove.feedback {
        case .missed: return "Route Map is back in its spot. Tap Drag and try again."
        case .cancelled: return "Drag canceled. Tap Drag to try again."
        case .startOnFile: return "Slide the pointer onto Route Map, then tap Drag."
        case nil: return "Tap Drag on the keyboard to pick up Route Map."
        }
    }

    private var spokenDragInstruction: String {
        if fileMove.carrying && !fileMove.hoveringDestination {
            return "Route Map is picked up. Use the pointer actions on the Click button to move it over Trips. Trips is to the right of Route Map."
        }
        if !fileMove.holding && fileMove.feedback == .startOnFile {
            return "Use the pointer actions on the Click button to move onto Route Map, then activate Drag."
        }
        return dragInstruction
    }

    private func selectEdit(_ point: CGPoint) {
        guard outcomes[.edit] == nil,
              (0.43...0.67).contains(point.y), point.x >= EditPracticeScene.leading else { return }
        let index = Int((point.x - EditPracticeScene.leading) / EditPracticeScene.glyphWidth)
        edit.selectWord(at: EditPracticeScene.windowStart(edit) + index)
    }

    private func startReading() {
        let artSize = ReadPracticeScene.artSize
        zoom.startReading(.init(intent: CGPoint(x: 0.49, y: 0.53), pointer: nil),
                          video: artSize, logicalSize: artSize)
        if zoom.zoom.isZoomed { reading.startReading() }
    }

    private func chooseZoom(_ level: CGFloat) {
        zoom.setPictureZoom(level, video: ReadPracticeScene.artSize, documentWindow: false)
        if level == StreamZoom.minScale && reading.showWholeView() {
            record(.completed, lesson: .read)
        }
    }

    private func record(_ outcome: PracticeOutcome, lesson: PracticeLesson) {
        guard outcomes[lesson] == nil else { return }
        outcomes[lesson] = outcome
        onProgress(lesson, outcome)
    }

    private func advance(from current: PracticeLesson) {
        switch current {
        case .read: lesson = .edit
        case .edit: lesson = .drag
        case .drag: lesson = nil
        }
    }

    private var recap: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Practice summary")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 1) {
                ForEach(PracticeLesson.allCases, id: \.self) { lesson in
                    let completed = outcomes[lesson] == .completed
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                        : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Label {
                            Text(lesson.title)
                        } icon: {
                            Image(systemName: lesson.symbol)
                                .foregroundStyle(Palette.accent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Label(completed ? "Completed" : "Skipped",
                              systemImage: completed ? "checkmark.circle.fill" : "forward.circle")
                            .foregroundStyle(completed ? Palette.accent : Palette.barLabel)
                            .font(.footnote.weight(.medium))
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(14)
                    .background(Palette.control)
                    .accessibilityElement(children: .combine)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            primary("Done", symbol: "checkmark") { onFinish(outcomes) }
                .accessibilityIdentifier("practice-done")
            Button {
                reading = PracticeReading()
                zoom.reset()
                edit = PracticeEdit()
                fileMove = PracticeFileMove()
                editPointer = CGPoint(x: 0.39, y: 0.53)
                outcomes = [:]
                lesson = .read
            } label: {
                Label("Replay", systemImage: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Palette.accent)
            .buttonStyle(.plain)
            .accessibilityIdentifier("practice-replay")
        }
        .frame(maxWidth: 430)
    }

    private func primary(_ label: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(label)
                Spacer()
                Image(systemName: symbol)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 15)
            .frame(minHeight: 44)
            .foregroundStyle(Palette.trackpad)
            .background(Palette.accent, in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

private extension PracticeLesson {
    var title: String {
        switch self {
        case .read: "Read a timetable"
        case .edit: "Correct a word"
        case .drag: "Move a file"
        }
    }

    var symbol: String {
        switch self {
        case .read: "text.magnifyingglass"
        case .edit: "pencil"
        case .drag: "folder"
        }
    }
}

private struct ReadPracticeScene: View {
    static let artSize = CGSize(width: 960, height: 384)

    let model: PracticeReading
    @ObservedObject var zoom: StreamZoomModel
    let height: CGFloat
    let onRead: () -> Void
    let onLevel: (CGFloat) -> Void
    let onAnswer: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(instruction)
                .font(.subheadline)
                .foregroundStyle(Palette.barLabel)
                .fixedSize(horizontal: false, vertical: true)
            GeometryReader { proxy in
                let picture = StreamZoom.videoRect(in: CGRect(origin: .zero, size: proxy.size),
                                                   videoSize: Self.artSize)
                timetable(scale: picture.width / Self.artSize.width)
                    .frame(width: picture.width, height: picture.height)
                    .position(x: picture.midX, y: picture.midY)
                    .scaleEffect(zoom.zoom.scale)
                    .offset(zoom.zoom.offset)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .background(Color(hex: 0x172234))
                    .clipShape(.rect(cornerRadius: 14))
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { zoom.paneResized(to: $0) }
            }
            .frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekend ferry timetable")
            .accessibilityValue(zoom.zoom.isZoomed ? spokenTimetable : "Use Picture Zoom, then Read to magnify it.")
            .accessibilityIdentifier("practice-timetable")

            CoverZoomControl(scale: zoom.zoom.scale,
                             reading: .init(title: "Read", symbol: "arrow.up.left.and.arrow.down.right",
                                            hint: "Magnify the ferry timetable.", perform: onRead),
                             enabled: model.step != .wholeView || zoom.zoom.isZoomed,
                             usesSheetAtAccessibilitySizes: true, setLevel: onLevel)
                .frame(maxWidth: .infinity, alignment: .trailing)

            if model.step == .answer {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { choices }
                    VStack(spacing: 8) { choices }
                }
                if model.wrongAnswer {
                    Text("Try again. Follow the Harbor Point row to the departure time.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.accent)
                        .accessibilityIdentifier("practice-read-retry")
                }
            }
        }
    }

    private var spokenTimetable: String {
        PracticeReading.rows.map { "\($0.0) departs at \($0.1)." }.joined(separator: " ")
    }

    private var instruction: String {
        switch model.step {
        case .open: "Open Aa (Picture Zoom), then tap Read to enlarge the timetable."
        case .answer: "What time does the ferry to Harbor Point depart?"
        case .wholeView:
            zoom.zoom.isZoomed
                ? "10:35 is correct. Open Aa and choose 1× Whole View."
                : "You found the departure and returned to the full timetable."
        }
    }

    @ViewBuilder private var choices: some View {
        ForEach(PracticeReading.choices, id: \.self) { time in
            Button {
                onAnswer(time)
            } label: {
                Text(time)
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Palette.control, in: .rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("practice-time-\(time)")
        }
    }

    private func timetable(scale: CGFloat) -> some View {
        let blue = Color(hex: 0x1E4663)
        return ZStack {
            Color(hex: 0x213651)
            HStack(spacing: 26 * scale) {
                VStack(alignment: .leading, spacing: 5 * scale) {
                    Image(systemName: "ferry.fill")
                        .font(.system(size: max(1, 39 * scale), weight: .medium))
                        .padding(.bottom, 12 * scale)
                    Text("Bay Ferry")
                        .font(.system(size: max(1, 29 * scale), weight: .semibold))
                    Text("Weekend timetable")
                        .font(.system(size: max(1, 17 * scale)))
                        .foregroundStyle(Color(hex: 0xBBD5EE))
                }
                .foregroundStyle(Color(hex: 0xEEF6FF))
                .frame(width: 174 * scale, alignment: .leading)
                VStack(spacing: 0) {
                    scheduleRow("Destination", "Departs", scale: scale)
                        .font(.system(size: max(1, 13 * scale), weight: .bold))
                        .foregroundStyle(Color(hex: 0xF0F7FA))
                        .background(blue)
                    ForEach(PracticeReading.rows.indices, id: \.self) { index in
                        let row = PracticeReading.rows[index]
                        scheduleRow(row.0, row.1, scale: scale)
                            .font(.system(size: max(1, 16 * scale), weight: .medium))
                            .foregroundStyle(Color(hex: 0x172A3A))
                            .background(index.isMultiple(of: 2) ? Color(hex: 0xF4F4EA) : Color(hex: 0xE6ECED))
                    }
                }
                .frame(width: 280 * scale)
                .clipShape(.rect(cornerRadius: 9 * scale))
                Spacer(minLength: 0)
            }
            .padding(.leading, 129 * scale)
        }
        .accessibilityHidden(true)
    }

    private func scheduleRow(_ destination: String, _ time: String, scale: CGFloat) -> some View {
        HStack {
            Text(destination)
            Spacer()
            Text(time).monospacedDigit()
        }
        .padding(.horizontal, 17 * scale)
        .frame(height: 31 * scale)
    }
}

private struct EditPracticeScene: View {
    static let leading: CGFloat = 0.08
    static let glyphWidth: CGFloat = 0.026
    static let maxVisible = 31

    let edit: PracticeEdit
    let pointer: CGPoint
    let onSelect: (CGPoint) -> Void

    private let paper = Color(hex: 0xF8F2E5)

    static func windowStart(_ edit: PracticeEdit) -> Int {
        min(max(0, edit.selection.upperBound - maxVisible + 2), max(0, edit.text.count - maxVisible))
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let start = Self.windowStart(edit)
            let length = min(edit.text.count - start, Self.maxVisible)
            let cell = size.width * Self.glyphWidth
            ZStack(alignment: .topLeading) {
                paper
                VStack(alignment: .leading, spacing: 4) {
                    Label("Pier Note", systemImage: "note.text")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(hex: 0x524839))
                    Rectangle().fill(Color(hex: 0xDED4C0)).frame(height: 1)
                }
                .padding(.horizontal, size.width * Self.leading)
                .padding(.top, 14)
                HStack(spacing: 0) {
                    ForEach(start..<(start + length), id: \.self) { index in
                        Text(String(edit.text[index]))
                            .frame(width: cell, height: 26)
                            .background {
                                if edit.selection.contains(index) {
                                    Color(hex: 0xA6C4FC)
                                } else if edit.highlight?.contains(index) == true {
                                    Color(hex: 0xFFE4A2)
                                }
                            }
                    }
                }
                .font(.system(size: cell * 1.53, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(hex: 0x28241D))
                .padding(.leading, size.width * Self.leading)
                .offset(y: size.height * 0.55 - 13)
                if edit.selection.isEmpty && !edit.isCorrect {
                    Rectangle()
                        .fill(Color(hex: 0x315DC0))
                        .frame(width: 1.5, height: 23)
                        .position(x: size.width * Self.leading + cell * CGFloat(edit.selection.lowerBound - start),
                                  y: size.height * 0.55)
                }
                if !edit.isCorrect {
                    PracticePointer()
                        .position(x: pointer.x * size.width, y: pointer.y * size.height)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(Rectangle())
            .onTapGesture { point in
                guard size.width > 0, size.height > 0 else { return }
                onSelect(CGPoint(x: point.x / size.width, y: point.y / size.height))
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pier Note")
        .accessibilityValue(String(edit.text))
        .accessibilityIdentifier("practice-note")
        .accessibilityAction(named: "Select “form”") {
            let index = edit.text.indices.first { position in edit.text[position...].starts(with: "form") }
            if let index, index >= Self.windowStart(edit) {
                onSelect(CGPoint(x: Self.leading + (CGFloat(index - Self.windowStart(edit)) + 0.5) * Self.glyphWidth,
                                 y: 0.55))
            }
        }
    }
}

private struct FilePracticeScene: View {
    let fileMove: PracticeFileMove

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Color(hex: 0x21364B)
                Label("Files", systemImage: "folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(hex: 0xCADBEB))
                    .padding(.top, 9)
                    .padding(.leading, 14)
                tile(in: PracticeFileMove.source, size: size) {
                    if fileMove.carrying || fileMove.movedFile {
                        Image(systemName: "plus")
                            .foregroundStyle(Color(hex: 0xBBD6EE).opacity(0.5))
                    } else {
                        file
                    }
                }
                tile(in: PracticeFileMove.destination, size: size, active: fileMove.hoveringDestination) {
                    VStack(spacing: 2) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x8BBEF2))
                        Text(fileMove.movedFile ? "Trips · 1 file" : "Trips")
                            .font(.caption2.weight(.semibold))
                    }
                }
                let hotspot = CGPoint(x: fileMove.pointer.x * size.width, y: fileMove.pointer.y * size.height)
                if fileMove.carrying,
                   let frame = LiftedFinderFile.frame(near: hotspot, in: CGRect(origin: .zero, size: size)) {
                    PracticeLiftedFile()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if !fileMove.movedFile {
                    PracticePointer()
                        .position(x: hotspot.x, y: hotspot.y)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Files")
        .accessibilityValue(fileMove.movedFile ? "Route Map in Trips"
                            : fileMove.hoveringDestination ? "Route Map over Trips"
                            : fileMove.carrying ? "Route Map picked up"
                            : fileMove.holding ? "Mouse held. No file picked up."
                            : "Route Map beside Trips")
        .accessibilityIdentifier("practice-files")
    }

    private var file: some View {
        VStack(spacing: 3) {
            Image(systemName: "map.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color(hex: 0xBEE1CF))
            Text("Route Map")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
    }

    private func tile<Content: View>(in rect: CGRect, size: CGSize, active: Bool = false,
                                      @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: rect.width * size.width, height: rect.height * size.height)
            .background(active ? Color(hex: 0x315B7D) : Color(hex: 0x284157), in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color(hex: 0x91C8FF).opacity(active ? 1 : 0.28), lineWidth: 1)
            }
            .position(x: rect.midX * size.width, y: rect.midY * size.height)
    }
}

private struct PracticeLiftedFile: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.layer.addSublayer(HEVCDisplayView.makeLiftedFileLayer())
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private struct PracticePointer: View {
    var body: some View {
        Image(systemName: "cursorarrow")
            .font(.system(size: 15, weight: .heavy))
            .foregroundStyle(Color.white)
            .shadow(color: .black, radius: 1.5, x: 0, y: 1)
            .offset(x: 5, y: 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
