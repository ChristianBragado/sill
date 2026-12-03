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
        events.append(event)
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
        var errorMessage: String?
        func button(_ name: String) throws -> UIButton {
            guard let cap = view.subviews.first(where: { $0.accessibilityIdentifier == "shared-key-" + name }) as? UIButton,
                  view.window != nil, !cap.bounds.isEmpty else { throw MissingCap(name: name) }
            return cap
        }
        func point(_ name: String) throws -> CGPoint {
            let cap = try button(name)
            return CGPoint(x: cap.frame.midX, y: cap.frame.midY)
        }
        func dragStatusVisible() -> Bool {
            view.layoutIfNeeded()
            guard let status = view.subviews.first(where: { $0.accessibilityIdentifier == "shared-drag-status" }) else { return false }
            return !status.isHidden && !status.bounds.isEmpty && status.accessibilityLabel?.hasPrefix("Dragging.") == true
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
            let duringDrag = dragStatusVisible()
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
            try tap("Drag")
            let latchVisible = dragStatusVisible() && dragButton.currentTitle == "Drop"
                && secondaryButton.currentTitle == "Cancel" && keyFrames() == idleFrames
            try tap("q")
            try tap("Primary click")
            let stroke = try down("d")
            try move(stroke, to: "j")
            up(stroke)
            try tap("Drag")
            await check("One-finger drag and drop keep the deck in place") { events in
                idleControls && latchVisible && !dragStatusVisible() && keyFrames() == idleFrames
                    && dragButton.currentTitle == "Drag" && secondaryButton.currentTitle == "Right click"
                    && actions(events) == [.leftDragDown, .move, .leftUp] && events.count == 3
            }

            let primaryButton = try button("Primary click")
            func perform(_ name: String) -> Bool {
                guard let action = primaryButton.accessibilityCustomActions?.first(where: { $0.name == name }) else { return false }
                return action.actionHandler?(action) ?? false
            }
            let canStart = perform("Start drag")
            let announced = primaryButton.accessibilityValue == "Mouse held" && dragButton.accessibilityLabel == "Drop"
                && secondaryButton.accessibilityLabel == "Cancel drag"
                && primaryButton.accessibilityCustomActions?.contains(where: { $0.name == "Drop" }) == true
            let canMove = perform("Move pointer right")
            try tap("Secondary click") // The same cap now reads Cancel.
            await check("Assistive drag cancels before releasing the button") { events in
                canStart && announced && canMove && !dragStatusVisible() && primaryButton.accessibilityValue == nil
                    && canceledDrag(events, after: [.leftDragDown, .move])
            }

            try tap("Drag")
            let previousSource = client.active
            client.active = previousSource == .desktop ? .none : .desktop
            client.active = previousSource
            await check("Source change cancels the old drag") { events in
                !dragStatusVisible() && canceledDrag(events, after: [.leftDragDown])
            }

            try tap("Drag")
            await drainInput()
            client.connectedAt = Date()
            view.bind(client, active: true)
            try tap("Primary click")
            await check("Replacement connection receives no stale release") { events in
                !dragStatusVisible() && actions(events) == [.leftDragDown, .leftDown, .leftUp] && events.count == 3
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
        } catch { errorMessage = String(describing: error) }

        collect(false)
        let runID = UserDefaults.standard.string(forKey: "SillKeyboardCheckRun").flatMap(UUID.init(uuidString:)) ?? UUID()
        let receipt = Receipt(runID: runID, passed: results.count == 13 && results.allSatisfy(\.passed) && errorMessage == nil, results: results, error: errorMessage)
        do {
            let url = URL.cachesDirectory.appending(path: "SillSharedKeyboardCheck.json")
            try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
            print("Shared keyboard check: \(receipt.passed ? "passed" : "failed") (\(results.count) cases).")
        } catch { print("Shared keyboard check: could not save the receipt: \(error)") }
    }
}
#endif
