#if DEBUG
import UIKit
import StreamProtocol

/// A bounded fixture for the layout harness's private mock client. Accepts only its serialized Sill
/// messages. It has no network listener, UI automation service or route to a real Mac.
final class SharedKeyboardCheck {
    static var requested: Bool {
        let defaults = UserDefaults.standard
        return CommandLine.arguments.contains("-SillSharedKeyboardCheck") && defaults.bool(forKey: "SillSharedKeyboardCheck")
            && defaults.string(forKey: "SillLayout") != nil && !defaults.bool(forKey: "SillLive")
            && defaults.string(forKey: "SillConnect") == nil
    }

    private let lock = NSLock()
    private var events: [InputEvent] = []
    private var malformed = false
    private var collecting = false
    private var started = false
    private var finderAttempt: UUID?
    private struct Result: Codable { let name: String; let passed: Bool; let inputs: [InputEvent] }
    private struct Receipt: Codable { let runID: UUID; let passed: Bool; let results: [Result]; let error: String? }

    func receive(_ frame: Data) {
        guard let header = StreamMessage.parseHeader(frame), header.kind == .input else { return }
        lock.lock()
        defer { lock.unlock() }
        guard collecting else { return }
        let body = frame.dropFirst(StreamMessage.headerLength)
        guard body.count == header.payloadLength, events.count < 128,
              let event = try? JSONDecoder().decode(InputEvent.self, from: body) else { malformed = true; return }
        if case .pointer(.leftDragDown, _, _) = event { finderAttempt = FinderDrag.attempt(in: Data(body)) }
        events.append(event)
    }

    private func dragReceipt() -> FinderDragReceipt? {
        lock.lock()
        defer { lock.unlock() }
        return finderAttempt.map(FinderDragReceipt.init(attempt:))
    }

    private func take() -> ([InputEvent], Bool) {
        lock.lock()
        defer { lock.unlock() }
        let batch = (events, !malformed)
        events.removeAll(keepingCapacity: true)
        malformed = false
        return batch
    }

    private func collect(_ enabled: Bool) {
        lock.lock()
        collecting = enabled
        lock.unlock()
    }

    @MainActor func start(on surface: SharedKeyboardSurface, client: StreamClient) {
        guard !started else { return }
        started = true
        Task { @MainActor in await run(surface, client: client) }
    }

    private struct MissingCap: Error { let name: String }

    /// Real coordinates from the mounted key caps enter the view's ordinary touch handlers.
    /// The samples are synthetic. UIKit's device-level touch delivery is exercised separately by XCTest.
    private final class Contact: UITouch {
        var point: CGPoint = .zero
        override func location(in view: UIView?) -> CGPoint { point }
    }

    @MainActor private func run(_ view: SharedKeyboardSurface, client: StreamClient) async {
        var results: [Result] = []
        var expectedCount = 21
        var errorMessage: String?
        func button(_ name: String) throws -> UIButton {
            guard let cap = view.subviews.first(where: { $0.accessibilityIdentifier == "shared-key-" + name }) as? UIButton,
                  view.window != nil, !cap.bounds.isEmpty else { throw MissingCap(name: name) }
            return cap
        }
        func point(_ name: String) throws -> CGPoint {
            view.layoutIfNeeded() // The Fn layer replaces its buttons between successive test taps.
            let cap = try button(name)
            return CGPoint(x: cap.frame.midX, y: cap.frame.midY)
        }
        func dragStatus() -> String? {
            view.layoutIfNeeded()
            guard let status = view.subviews.first(where: { $0.accessibilityIdentifier == "shared-drag-status" }),
                  !status.isHidden, !status.bounds.isEmpty else { return nil }
            return status.accessibilityLabel
        }
        func dragStatusVisible() -> Bool { dragStatus() != nil }
        func savePhoto(_ name: String) {
            guard UserDefaults.standard.bool(forKey: "SillKeyboardCheckPhotos"), let window = view.window,
                  let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
            let photo = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try? photo.pngData()?.write(to: cache.appendingPathComponent("shared-\(name).png"), options: .atomic)
        }
        func keyFrames() -> [CGRect] { view.subviews.compactMap { ($0 as? UIButton)?.frame } }
        func down(_ name: String) throws -> Contact {
            let touch = Contact()
            touch.point = try point(name)
            guard view.hitTest(touch.point, with: nil) === view else { throw MissingCap(name: name) }
            view.touchesBegan([touch], with: nil)
            return touch
        }
        func up(_ contact: Contact) { view.touchesEnded([contact], with: nil) }
        func tap(_ name: String) throws { up(try down(name)) }
        func move(_ contact: Contact, to name: String) throws {
            contact.point = try point(name)
            view.touchesMoved([contact], with: nil)
        }
        func accentBackdrop() -> UIControl? {
            view.window?.subviews.first { $0.accessibilityIdentifier == "shared-accent-backdrop" } as? UIControl
        }
        func accentTray() -> UIStackView? {
            accentBackdrop()?.subviews.first { $0.accessibilityIdentifier == "shared-keyboard-accents" } as? UIStackView
        }
        func accentButton(_ letter: String) throws -> UIButton {
            guard let option = accentTray()?.arrangedSubviews.compactMap({ $0 as? UIButton })
                .first(where: { $0.currentTitle == letter }) else { throw MissingCap(name: letter) }
            return option
        }
        func hold(_ key: String) async throws -> Contact {
            let contact = try down(key)
            try await Task.sleep(for: .milliseconds(560))
            return contact
        }
        func slideToAccent(_ letter: String, with contact: Contact) throws {
            let option = try accentButton(letter)
            contact.point = view.convert(option.center, from: option.superview)
            view.touchesMoved([contact], with: nil)
        }
        func trayFitsWindow() -> Bool {
            guard let window = view.window, let tray = accentTray() else { return false }
            return window.bounds.inset(by: window.safeAreaInsets).contains(tray.frame)
                && tray.arrangedSubviews.allSatisfy { $0.bounds.width >= 43.5 && $0.bounds.height >= 43.5 }
        }
        func drainInput() async {
            // Wait for all preceding input blocks to run, then for the pending 8 ms move flush.
            await withCheckedContinuation { done in
                let queue = client.queue
                queue.async { queue.asyncAfter(deadline: .now() + 0.025) { done.resume() } }
            }
        }
        func check(_ name: String, accepts: ([InputEvent]) -> Bool) async {
            await drainInput()
            let (batch, valid) = take()
            results.append(Result(name: name, passed: valid && accepts(batch), inputs: batch))
        }
        func actions(_ events: [InputEvent]) -> [PointerAction] {
            events.compactMap { event in
                if case .pointer(let action, _, _) = event { return action }
                return nil
            }
        }
        func canceledDrag(_ events: [InputEvent], after prefix: [PointerAction]) -> Bool {
            guard events.count == prefix.count + 3,
                  events[prefix.count] == .key(hidUsage: 0x29, down: true, modifiers: 0),
                  events[prefix.count + 1] == .key(hidUsage: 0x29, down: false, modifiers: 0) else { return false }
            return actions(events) == prefix + [.leftUp]
        }
        do {
            for _ in 0..<60 {
                if view.window != nil && view.bounds.width > 0 && (try? point("q")) != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            await drainInput()
            collect(true)
            client.hostFreshDrag = true
            for name in ["d", "u", "o", "Space", "o", "k"] { try tap(name) }
            await check("Type a known phrase") { events in
                events == [.text("d"), .text("u"), .text("o"),
                           .key(hidUsage: 0x2c, down: true, modifiers: 0),
                           .key(hidUsage: 0x2c, down: false, modifiers: 0), .text("o"), .text("k")]
            }

            let fullCover = (try? button("Function keys")) != nil
            if fullCover {
                expectedCount += 2
                let letters = try ["q", "a", "z"].map(point)
                let arrows = try ["Left arrow", "Up arrow", "Down arrow", "Right arrow"].map(point)
                let geometry = letters[0].y < letters[1].y && letters[1].y < letters[2].y
                    && arrows[0].x < arrows[1].x && arrows[1].x == arrows[2].x
                    && arrows[1].y < arrows[2].y && arrows[2].x < arrows[3].x
                try tap("Tab")
                try tap("Left arrow")
                try tap("Up arrow")
                try tap("Down arrow")
                try tap("Right arrow")
                try tap("Escape")
                try tap("Function keys")
                try tap("F12")
                try tap("Function keys")
                await check("Full cover Tab, inverted-T arrows, Escape and F12 use their physical keys") { events in
                    let usages: [UInt16] = [0x2B, 0x50, 0x52, 0x51, 0x4F, 0x29, 0x45]
                    return geometry && events == usages.flatMap { KeyChord.press($0, with: []) }
                }
                try tap("Caps Lock")
                try tap("a")
                try tap("Caps Lock")
                let rightShift = try down("Right Shift")
                try tap("1")
                up(rightShift)
                await check("Caps Lock and right Shift produce capitals and shifted numbers") { events in
                    let flag = KeyModifiers.shift.rawValue
                    return events == [.text("A"), .key(hidUsage: 0xE5, down: true, modifiers: flag),
                                      .key(hidUsage: 0x1E, down: true, modifiers: flag),
                                      .key(hidUsage: 0x1E, down: false, modifiers: flag),
                                      .key(hidUsage: 0xE5, down: false, modifiers: 0)]
                }
            }

            for n in 0..<20 {
                let contact = try down(n.isMultiple(of: 2) ? "q" : "p")
                try move(contact, to: n.isMultiple(of: 2) ? "p" : "q")
                up(contact)
                await drainInput()
            }
            await check("20 swipes across letters") { events in
                events.count == 20 && events.allSatisfy { if case .pointer(.move, _, _) = $0 { return true }; return false }
            }

            let primary = try down("Primary click")
            let beforeDrag = !dragStatusVisible()
            let drag = try down("a")
            try move(drag, to: "l")
            let duringDrag = dragStatus()?.hasPrefix("Mouse held.") == true
            up(drag)
            let afterMotion = dragStatusVisible()
            up(primary)
            let afterDrag = !dragStatusVisible()
            try tap("Secondary click")
            await check("Drag and secondary click") { events in
                beforeDrag && duringDrag && afterMotion && afterDrag
                    && actions(events) == [.leftDown, .move, .leftUp, .rightDown, .rightUp] && events.count == 5
            }

            let first = try down("r"), second = try down("t")
            first.point.y += 40
            second.point.y += 40
            view.touchesMoved([first, second], with: nil)
            view.touchesEnded([first, second], with: nil)
            await check("Two-finger scroll") { events in
                guard events.count == 3, case .scrollGesture(.began, _, _) = events[0],
                      case .scroll(_, _, _, let dy) = events[1], case .scrollGesture(.ended, _, _) = events[2] else { return false }
                return dy != 0
            }

            let command = try down("Command")
            try tap("a")
            up(command)
            await check("Command-A") { events in
                let flag = UInt64(1 << 20)
                return events == [.key(hidUsage: 0xE3, down: true, modifiers: flag),
                                  .key(hidUsage: 4, down: true, modifiers: flag), .key(hidUsage: 4, down: false, modifiers: flag),
                                  .key(hidUsage: 0xE3, down: false, modifiers: 0)]
            }

            if fullCover {
                expectedCount += 3
                let commandUsage: UInt16 = 0xE3
                let cmdDown = InputEvent.key(hidUsage: commandUsage, down: true, modifiers: 1 << 20)
                let cmdUp = InputEvent.key(hidUsage: commandUsage, down: false, modifiers: 0)
                try tap("Command")
                try tap("a")
                try tap("a")
                await check("Tap Command, then A, then a plain A") { events in
                    events == [cmdDown, .key(hidUsage: 4, down: true, modifiers: 1 << 20),
                               .key(hidUsage: 4, down: false, modifiers: 1 << 20), cmdUp, .text("a")]
                }

                try tap("Command")
                try tap("Command")
                try tap("a")
                await check("Tapping Command again cancels the latch") { events in
                    events == [cmdDown, cmdUp, .text("a")]
                }

                try tap("Command")
                let previousSource = client.active
                client.active = previousSource == .desktop ? .none : .desktop
                client.active = previousSource
                try tap("a")
                await check("Changing the source releases a latched Command") { events in
                    events == [cmdDown, cmdUp, .text("a")]
                }
            }

            let shift = try down("Shift"), pressed = try down("Primary click")
            view.touchesCancelled([shift, pressed], with: nil)
            await check("Cancel while Shift and primary are down") { events in
                guard events.count == 4, case .key(0xE1, true, _) = events[0], case .pointer(.leftDown, _, _) = events[1] else { return false }
                return events.contains(.key(hidUsage: 0xE1, down: false, modifiers: 0))
                    && events.contains { if case .pointer(.leftUp, _, _) = $0 { return true }; return false }
            }

            let idleFrames = keyFrames()
            let dragButton = try button("Drag")
            let secondaryButton = try button("Secondary click")
            let idleControls = dragButton.currentTitle == "Drag" && secondaryButton.currentTitle == "Right click"
            client.displayView.debugFrameSize(client.videoSize)
            try tap("Drag")
            let latchVisible = dragStatus()?.hasPrefix("Mouse held.") == true && dragButton.currentTitle == "Release"
                && secondaryButton.currentTitle == "Cancel" && keyFrames() == idleFrames
            try tap("q")
            try tap("Primary click")
            let stroke = try down("d")
            try move(stroke, to: "j")
            up(stroke)
            await drainInput()
            guard let receipt = dragReceipt() else { throw MissingCap(name: "Tagged Finder drag") }
            client.setOwnPointer(CGPoint(x: 0.4, y: 0.42), from: .trackpad)
            let stillHeld = client.displayView.debugLiftedFileFrame == nil && dragButton.currentTitle == "Release"
            let ignoredOtherAttempt = !client.debugConfirmSharedFinderDrag(FinderDragReceipt(attempt: UUID()))
            savePhoto("drag-held")
            let confirmedOnce = client.debugConfirmSharedFinderDrag(receipt) && !client.debugConfirmSharedFinderDrag(receipt)
            let firstFile = client.displayView.debugLiftedFileFrame
            let pickedUp = client.sharedFinderDragConfirmed && dragStatus()?.hasPrefix("File picked up.") == true
                && dragButton.currentTitle == "Drop" && dragButton.accessibilityLabel == "Drop" && keyFrames() == idleFrames
            client.setOwnPointer(CGPoint(x: 0.48, y: 0.5), from: .trackpad)
            let movedFile = client.displayView.debugLiftedFileFrame
            // The full cover displays a pickup on its Drag cap. A split displays the moving file as well.
            let followed = fullCover ? client.displayView.window == nil
                : firstFile.flatMap { first in movedFile.map { $0.minX > first.minX && $0.minY > first.minY } } == true
            try await Task.sleep(for: .milliseconds(180))
            savePhoto("drag-lifted")
            client.setOwnPointer(CGPoint(x: 0.995, y: 0.995), from: .trackpad)
            savePhoto("drag-edge")
            try tap("Drag")
            let cleared = client.displayView.debugLiftedFileFrame == nil && !client.debugConfirmSharedFinderDrag(receipt)
            await check(fullCover ? "A matching Finder receipt changes Release to Drop on the full keyboard"
                        : "Only a matching Finder receipt lifts a file beside the pointer and changes Release to Drop") { events in
                idleControls && latchVisible && stillHeld && ignoredOtherAttempt && confirmedOnce && pickedUp && followed
                    && cleared && !dragStatusVisible() && keyFrames() == idleFrames
                    && dragButton.currentTitle == "Drag" && secondaryButton.currentTitle == "Right click"
                    && actions(events) == [.leftDragDown, .move, .leftUp] && events.count == 3
            }

            let primaryButton = try button("Primary click")
            func perform(_ name: String) -> Bool {
                guard let action = primaryButton.accessibilityCustomActions?.first(where: { $0.name == name }) else { return false }
                return action.actionHandler?(action) ?? false
            }
            let canStart = perform("Start drag")
            let announced = primaryButton.accessibilityValue == "Mouse held" && dragButton.accessibilityLabel == "Release"
                && secondaryButton.accessibilityLabel == "Cancel drag"
                && primaryButton.accessibilityCustomActions?.contains(where: { $0.name == "Release" }) == true
            let canMove = perform("Move pointer right")
            await drainInput()
            guard let cancelReceipt = dragReceipt() else { throw MissingCap(name: "Tagged Finder drag") }
            let wasCarrying = client.debugConfirmSharedFinderDrag(cancelReceipt) && client.sharedFinderDragConfirmed
                && (fullCover || client.displayView.debugLiftedFileFrame != nil)
            try tap("Secondary click") // The same cap now reads Cancel.
            let clearedAfterCancel = client.displayView.debugLiftedFileFrame == nil && !client.debugConfirmSharedFinderDrag(cancelReceipt)
            await check("Assistive drag cancels before releasing the button") { events in
                canStart && announced && canMove && wasCarrying && clearedAfterCancel
                    && !dragStatusVisible() && primaryButton.accessibilityValue == nil
                    && canceledDrag(events, after: [.leftDragDown, .move])
            }

            try tap("Drag")
            await drainInput()
            guard let switchReceipt = dragReceipt() else { throw MissingCap(name: "Tagged Finder drag") }
            let pickedUpBeforeSwitch = client.debugConfirmSharedFinderDrag(switchReceipt)
            let previousSource = client.active
            client.active = previousSource == .desktop ? .none : .desktop
            client.active = previousSource
            let clearedAfterSwitch = client.displayView.debugLiftedFileFrame == nil && !client.debugConfirmSharedFinderDrag(switchReceipt)
            await check("Source change cancels the old drag") { events in
                pickedUpBeforeSwitch && clearedAfterSwitch && !dragStatusVisible() && canceledDrag(events, after: [.leftDragDown])
            }

            try tap("Drag")
            await drainInput()
            guard let replacedReceipt = dragReceipt() else { throw MissingCap(name: "Tagged Finder drag") }
            let pickedUpBeforeReplacement = client.debugConfirmSharedFinderDrag(replacedReceipt)
            client.connectedAt = Date()
            view.bind(client, active: true)
            let clearedAfterReplacement = client.displayView.debugLiftedFileFrame == nil && !client.debugConfirmSharedFinderDrag(replacedReceipt)
            try tap("Primary click")
            await check("Replacement connection receives no stale release") { events in
                pickedUpBeforeReplacement && clearedAfterReplacement && !dragStatusVisible()
                    && actions(events) == [.leftDragDown, .leftDown, .leftUp] && events.count == 3
            }

            try tap("Drag")
            try tap("Drag")
            await check("Legacy host gets an ordinary down for Drag") { events in
                actions(events) == [.leftDown, .leftUp] && events.count == 2
            }

            let practice = SharedKeyboardSurface(frame: view.bounds)
            var local: [InputEvent] = []
            let anchor = CGPoint(x: 0.25, y: 0.6)
            let trackLocal: (InputEvent) -> Void = { local.append($0) }
            practice.bindPractice(anchor: anchor, reseed: 1, active: true, onInput: trackLocal)
            practice.layoutIfNeeded()
            func practiceDown(_ name: String) throws -> Contact {
                guard let cap = practice.subviews.first(where: { $0.accessibilityIdentifier == "shared-key-" + name }),
                      !cap.bounds.isEmpty else { throw MissingCap(name: name) }
                let touch = Contact()
                touch.point = CGPoint(x: cap.frame.midX, y: cap.frame.midY)
                practice.touchesBegan([touch], with: nil)
                return touch
            }
            let letter = try practiceDown("a")
            practice.touchesEnded([letter], with: nil)
            let dragLatch = try practiceDown("Drag")
            practice.touchesEnded([dragLatch], with: nil)
            let slide = try practiceDown("a")
            slide.point.x += practice.bounds.width * 2
            practice.touchesMoved([slide], with: nil)
            practice.touchesEnded([slide], with: nil)
            practice.endPractice()
            let dragEvents = Array(local.dropFirst())
            let dragPassed = local.first == .text("a")
                && dragEvents.first == .pointer(.leftDragDown, x: 0.25, y: 0.6)
                && dragEvents.dropFirst().first == .pointer(.move, x: 1, y: 0.6)
                && canceledDrag(dragEvents, after: [.leftDragDown, .move])
            results.append(Result(name: "Practice sends normalized input locally and cancels a latched drag on teardown",
                                  passed: dragPassed, inputs: local))

            local.removeAll()
            practice.bindPractice(anchor: anchor, reseed: 2, active: true, onInput: trackLocal)
            let pendingClick = try practiceDown("Primary click")
            practice.bindPractice(anchor: anchor, reseed: 2, active: false, onInput: trackLocal)
            practice.touchesEnded([pendingClick], with: nil)
            await drainInput()
            let (unexpectedLiveInput, valid) = take()
            results.append(Result(name: "Practice cancels a pending click on inactivity without reaching the live client",
                                  passed: valid && unexpectedLiveInput.isEmpty && canceledDrag(local, after: [.leftDown]),
                                  inputs: local))

            let accented = try await hold("e")
            try slideToAccent("é", with: accented)
            let choicesFit = trayFitsWindow()
            savePhoto("accent-selected")
            up(accented)
            await check("Hold and release on é sends one exact Unicode event") { events in
                choicesFit && accentTray() == nil && events == [.text("é")]
            }

            let strokeBeforeHold = try down("e")
            try move(strokeBeforeHold, to: "r")
            try await Task.sleep(for: .milliseconds(560))
            let noTrayAfterSlide = accentTray() == nil
            up(strokeBeforeHold)
            await check("Sliding before the hold points without typing") { events in
                noTrayAfterSlide && actions(events) == [.move] && events.count == 1
            }

            let cancelled = try await hold("a")
            let leftEdgeFits = trayFitsWindow()
            try move(cancelled, to: "Space")
            up(cancelled)
            let rightEdge = try await hold("o")
            let rightEdgeFits = trayFitsWindow()
            savePhoto("accent-edge")
            try move(rightEdge, to: "Space")
            up(rightEdge)
            await check("Edge choices stay on screen and releasing outside cancels") { events in
                leftEdgeFits && rightEdgeFits && accentTray() == nil && events.isEmpty
            }

            up(try await hold("e"))
            let stayedOpen = accentBackdrop()?.isUserInteractionEnabled == true
            try accentButton("è").sendActions(for: .primaryActionTriggered)
            await check("A stationary lift keeps choices available for a second tap") { events in
                stayedOpen && accentTray() == nil && events == [.text("è")]
            }

            up(try await hold("e"))
            let openBeforeDismiss = accentBackdrop()?.isUserInteractionEnabled == true
            accentBackdrop()?.sendActions(for: .touchUpInside)
            let dismissedByTap = accentTray() == nil
            up(try await hold("e"))
            let dismissedByEscape = accentBackdrop()?.accessibilityPerformEscape() == true
            await check("Tapping away from the open choices cancels silently") { events in
                openBeforeDismiss && dismissedByTap && dismissedByEscape && accentTray() == nil && events.isEmpty
            }

            let heldShift = try down("Shift")
            let uppercase = try await hold("e")
            try slideToAccent("É", with: uppercase)
            up(uppercase)
            up(heldShift)
            await check("Physical Shift sends É and stays held until released") { events in
                let down = InputEvent.key(hidUsage: 0xE1, down: true, modifiers: 1 << 17)
                let released = InputEvent.key(hidUsage: 0xE1, down: false, modifiers: 0)
                return events == [down, released, .text("É"), down, released]
            }

            let accentKey = try button("e")
            let action = accentKey.accessibilityCustomActions?.first { $0.name == "Type é" }
            let performed = action.map { $0.actionHandler?($0) == true } == true
            await check("The e key exposes an assistive action that types é") { events in
                performed && events == [.text("é")]
            }

            client.hostFreshDrag = true
            try tap("Drag")
            let heldFile = try await hold("e")
            let dragStayedActive = dragStatusVisible() && accentTray() == nil && (accentKey.accessibilityCustomActions?.isEmpty ?? true)
            try move(heldFile, to: "r")
            up(heldFile)
            try tap("Drag")
            await check("A held Finder drag takes precedence over the accent hold") { events in
                dragStayedActive && actions(events) == [.leftDragDown, .move, .leftUp] && events.count == 3
            }
        } catch { errorMessage = String(describing: error) }

        collect(false)
        let runID = UserDefaults.standard.string(forKey: "SillKeyboardCheckRun").flatMap(UUID.init(uuidString:)) ?? UUID()
        let receipt = Receipt(runID: runID, passed: results.count == expectedCount && results.allSatisfy(\.passed) && errorMessage == nil, results: results, error: errorMessage)
        do {
            let url = URL.cachesDirectory.appending(path: "SillSharedKeyboardCheck.json")
            try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
            print("Shared keyboard check: \(receipt.passed ? "passed" : "failed") (\(results.count) cases).")
        } catch { print("Shared keyboard check: could not save the receipt: \(error)") }
    }
}
#endif
