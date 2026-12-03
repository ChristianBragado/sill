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

    @MainActor func start(on surface: SharedKeyboardSurface, queue: DispatchQueue) {
        guard !started else { return }
        started = true
        Task { @MainActor in await run(surface, queue: queue) }
    }

    private struct MissingCap: Error { let name: String }

    /// Real coordinates from the mounted key caps enter the view's ordinary touch handlers.
    /// The samples are synthetic. UIKit's device-level touch delivery is exercised separately by XCTest.
    private final class Contact: UITouch {
        var point: CGPoint = .zero
        override func location(in view: UIView?) -> CGPoint { point }
    }

    @MainActor private func run(_ view: SharedKeyboardSurface, queue: DispatchQueue) async {
        var results: [Result] = []
        var errorMessage: String?
        func point(_ name: String) throws -> CGPoint {
            guard let cap = view.subviews.first(where: { $0.accessibilityIdentifier == "shared-key-" + name }),
                  view.window != nil, !cap.bounds.isEmpty else { throw MissingCap(name: name) }
            return CGPoint(x: cap.frame.midX, y: cap.frame.midY)
        }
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
                queue.async { queue.asyncAfter(deadline: .now() + 0.025) { done.resume() } }
            }
        }
        func check(_ name: String, accepts: ([InputEvent]) -> Bool) async {
            await drainInput()
            let (batch, valid) = take()
            results.append(Result(name: name, passed: valid && accepts(batch), inputs: batch))
        }
        do {
            for _ in 0..<60 {
                if view.window != nil && view.bounds.width > 0 && (try? point("q")) != nil { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            await drainInput()
            collect(true)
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
            let drag = try down("a")
            try move(drag, to: "l")
            up(drag)
            up(primary)
            try tap("Secondary click")
            await check("Drag and secondary click") { events in
                let actions: [PointerAction] = events.compactMap { event in
                    if case .pointer(let action, _, _) = event { return action }
                    return nil
                }
                return actions == [.leftDown, .move, .leftUp, .rightDown, .rightUp] && events.count == 5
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
        } catch { errorMessage = String(describing: error) }

        collect(false)
        let runID = UserDefaults.standard.string(forKey: "SillKeyboardCheckRun").flatMap(UUID.init(uuidString:)) ?? UUID()
        let receipt = Receipt(runID: runID, passed: results.count == 6 && results.allSatisfy(\.passed) && errorMessage == nil, results: results, error: errorMessage)
        do {
            let url = URL.cachesDirectory.appending(path: "SillSharedKeyboardCheck.json")
            try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
            print("Shared keyboard check: \(receipt.passed ? "passed" : "failed") (\(results.count) cases).")
        } catch { print("Shared keyboard check: could not save the receipt: \(error)") }
    }
}
#endif
